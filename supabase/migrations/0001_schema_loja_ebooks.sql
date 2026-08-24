-- ============================================================
-- Migration 0001 — Schema base + RLS
-- Loja de e-books (nutricionista) · Postgres / Supabase
-- ============================================================
--
-- MODELO DE SEGURANÇA (leia antes de mexer):
--   - O CLIENTE (React) fala com o Supabase usando a chave ANÔNIMA.
--     Toda leitura/escrita dele passa pela RLS abaixo.
--   - O WORKER (Cloudflare) usa a chave SERVICE_ROLE, que IGNORA a RLS.
--     Tudo que cria/muda pedido, entitlement, download e webhook é feito
--     SÓ pelo Worker. O cliente nunca escreve essas tabelas.
--   - service_role é equivalente a um login "sa". Nunca no bundle do front.
-- ============================================================

create extension if not exists "pgcrypto";  -- gen_random_uuid()

-- ------------------------------------------------------------
-- admin_users + is_admin()
-- Quem é admin fica numa tabela (só a Bianca no começo).
-- is_admin() é SECURITY DEFINER para checar sem expor a tabela.
-- ------------------------------------------------------------
create table public.admin_users (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.admin_users enable row level security;
-- sem policies: ninguém lê/escreve isso pelo client. Gerenciado via SQL/Worker.

create or replace function public.is_admin()
returns boolean
language sql
security definer
set search_path = public
stable
as $$
  select exists (
    select 1 from public.admin_users a where a.user_id = auth.uid()
  );
$$;

-- ------------------------------------------------------------
-- touch_updated_at() — trigger genérico de updated_at
-- ------------------------------------------------------------
create or replace function public.touch_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end $$;

-- ------------------------------------------------------------
-- products — metadado PÚBLICO do e-book (nada secreto aqui)
-- ------------------------------------------------------------
create table public.products (
  id          uuid primary key default gen_random_uuid(),
  slug        text not null unique,   -- URL legível: /p/introducao-alimentar
  title       text not null,
  subtitle    text,
  description text,
  price_cents integer not null check (price_cents >= 0),  -- BRL, em centavos
  cover_path  text,          -- capa (bucket PÚBLICO). Não é segredo.
  status      text not null default 'draft'
                check (status in ('draft','published')),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create trigger products_touch before update on public.products
  for each row execute function public.touch_updated_at();

-- slug só com minúscula, número e hífen (evita URL quebrada)
alter table public.products
  add constraint products_slug_format
  check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$');

alter table public.products enable row level security;

-- leitura pública só de publicados
create policy products_read_published on public.products
  for select using (status = 'published');
-- admin lê tudo (inclui rascunho). Policies SELECT são OR: admin vê tudo.
create policy products_admin_read_all on public.products
  for select using (public.is_admin());
-- escrita só admin (2ª tranca; o caminho canônico de escrita é o Worker)
create policy products_admin_insert on public.products
  for insert with check (public.is_admin());
create policy products_admin_update on public.products
  for update using (public.is_admin()) with check (public.is_admin());
create policy products_admin_delete on public.products
  for delete using (public.is_admin());

-- ------------------------------------------------------------
-- product_assets — chave PRIVADA do arquivo no R2 (segredo)
-- Separada de products de propósito: o público nunca lê isto.
-- ------------------------------------------------------------
create table public.product_assets (
  product_id uuid primary key references public.products(id) on delete cascade,
  file_path  text not null,     -- chave do arquivo no R2 (bucket privado)
  file_bytes bigint,
  updated_at timestamptz not null default now()
);
create trigger product_assets_touch before update on public.product_assets
  for each row execute function public.touch_updated_at();

alter table public.product_assets enable row level security;
-- só admin lê/escreve pelo client; o Worker (service_role) lê p/ gerar o link
create policy product_assets_admin_all on public.product_assets
  for all using (public.is_admin()) with check (public.is_admin());

-- ------------------------------------------------------------
-- orders — o pedido. Fatos do momento da compra ficam congelados.
-- ------------------------------------------------------------
create table public.orders (
  id                 uuid primary key default gen_random_uuid(),
  user_id            uuid not null references auth.users(id),
  product_id         uuid not null references public.products(id),
  -- congelados (imunes a mudança de preço/título do produto):
  product_title      text not null,
  amount_cents       integer not null check (amount_cents >= 0),
  currency           text not null default 'BRL',
  -- pagamento:
  status             text not null default 'pending'
                       check (status in ('pending','paid','refunded','failed','chargeback')),
  gateway            text,        -- 'mercadopago' | 'asaas'
  gateway_payment_id text,        -- id da transação no gateway
  payment_method     text,        -- 'pix' | 'card'
  -- comprador (PII / LGPD — base legal: obrigação fiscal + entrega):
  buyer_name         text,
  buyer_tax_id       text,        -- CPF, p/ carnê-leão e marca d'água
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  paid_at            timestamptz
);
-- idempotência a nível de pedido: um pagamento do gateway = um pedido
create unique index orders_gateway_payment_uidx
  on public.orders(gateway, gateway_payment_id)
  where gateway_payment_id is not null;

create trigger orders_touch before update on public.orders
  for each row execute function public.touch_updated_at();

alter table public.orders enable row level security;
create policy orders_read_own on public.orders
  for select using (user_id = auth.uid());
create policy orders_admin_read_all on public.orders
  for select using (public.is_admin());
-- SEM insert/update/delete p/ o client: pedido só nasce/muda no Worker.

-- ------------------------------------------------------------
-- entitlements — o DIREITO de acesso. É o que a área do cliente
-- e o link de download consultam. Reembolso revoga aqui sem
-- apagar o histórico do pedido.
-- ------------------------------------------------------------
create table public.entitlements (
  id             uuid primary key default gen_random_uuid(),
  user_id        uuid not null references auth.users(id),
  product_id     uuid not null references public.products(id),
  order_id       uuid not null references public.orders(id),
  status         text not null default 'active'
                   check (status in ('active','revoked')),
  granted_at     timestamptz not null default now(),
  revoked_at     timestamptz,
  download_limit integer         -- null = sem limite; ex.: 5
);
-- no máximo UM acesso ativo por (usuário, produto)
create unique index entitlements_active_uidx
  on public.entitlements(user_id, product_id) where status = 'active';

alter table public.entitlements enable row level security;
create policy entitlements_read_own on public.entitlements
  for select using (user_id = auth.uid());
create policy entitlements_admin_read_all on public.entitlements
  for select using (public.is_admin());
-- escrita só Worker (service_role).

-- ------------------------------------------------------------
-- downloads — log de cada link gerado / cada baixada.
-- Alimenta o número do dashboard e rastreia abuso.
-- ------------------------------------------------------------
create table public.downloads (
  id             uuid primary key default gen_random_uuid(),
  entitlement_id uuid not null references public.entitlements(id),
  user_id        uuid not null references auth.users(id),
  product_id     uuid not null references public.products(id),
  created_at     timestamptz not null default now(),
  ip             inet,
  user_agent     text,
  url_expires_at timestamptz
);
alter table public.downloads enable row level security;
create policy downloads_read_own on public.downloads
  for select using (user_id = auth.uid());
create policy downloads_admin_read_all on public.downloads
  for select using (public.is_admin());
-- inserts só pelo Worker (service_role).

-- ------------------------------------------------------------
-- webhook_events — toda notificação do gateway, crua.
-- unique(gateway,event_id) = a trava de idempotência.
-- ------------------------------------------------------------
create table public.webhook_events (
  id           uuid primary key default gen_random_uuid(),
  gateway      text not null,
  event_id     text not null,       -- id do evento no gateway
  event_type   text,
  payload      jsonb not null,
  status       text not null default 'received'
                 check (status in ('received','processed','ignored','error')),
  error_text   text,
  received_at  timestamptz not null default now(),
  processed_at timestamptz,
  unique (gateway, event_id)
);
alter table public.webhook_events enable row level security;
-- sem policies: nenhum acesso via client. Só service_role (Worker).

-- ------------------------------------------------------------
-- admin_dashboard_stats() — os quatro números, num RPC único.
-- SECURITY DEFINER + checagem de is_admin() interna.
-- ------------------------------------------------------------
create or replace function public.admin_dashboard_stats()
returns json
language plpgsql
security definer
set search_path = public
stable
as $$
declare result json;
begin
  if not public.is_admin() then
    raise exception 'not authorized';
  end if;

  select json_build_object(
    'sales_this_month', (
      select count(*) from orders
      where status = 'paid' and paid_at >= date_trunc('month', now())
    ),
    'revenue_cents_this_month', (
      select coalesce(sum(amount_cents),0) from orders
      where status = 'paid' and paid_at >= date_trunc('month', now())
    ),
    'total_customers', (
      select count(distinct user_id) from orders where status = 'paid'
    ),
    'downloads_this_month', (
      select count(*) from downloads
      where created_at >= date_trunc('month', now())
    )
  ) into result;

  return result;
end $$;

-- ============================================================
-- Como promover a Bianca a admin (rode UMA vez, com o uuid dela):
--   insert into public.admin_users (user_id)
--   values ('<uuid-do-auth.users-da-bianca>');
-- Pegue o uuid em Authentication > Users no painel do Supabase,
-- depois que ela fizer o primeiro login por link mágico.
-- ============================================================
