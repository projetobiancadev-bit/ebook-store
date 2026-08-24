# CLAUDE.md — Loja de e-books (nutricionista)

Contexto permanente do projeto. Leia antes de qualquer tarefa. As regras
em MAIÚSCULA/proibição não são sugestão: são invariantes de segurança.

Nome do projeto/repositório: **ebook-store** (pasta = repo = `name` do
package.json, todos idênticos). Repositório privado.

## O que é

Website onde uma nutricionista (Bianca Medeiros) vende e-books próprios.
Público final: mães/pais de bebês de 6m–2a. Dois lados:
- **Loja**: vitrine, página de produto, área do cliente logada.
- **Admin**: cadastro/edição de produto, dashboard com 4 números.

Não é plataforma de consulta. Não há prescrição dietética. Só venda de
arquivo digital (e-book).

## Stack e hospedagem

- **Front + backend**: **Next.js (App Router) + TypeScript**, num único
  projeto, publicado no Cloudflare via **adaptador OpenNext**.
- **Runtime**: Cloudflare Workers (V8 isolates, NÃO Node).
- **Renderização por área**:
  - Vitrine e página de produto → renderizadas no servidor (SSR/SSG).
    SEO e open graph são requisito: estranho precisa achar no Google e o
    link precisa ter preview no WhatsApp.
  - Área do cliente e admin → client-side atrás de login. Sem SEO.
- **Banco + Auth**: Supabase (Postgres + Auth). Free tier. Região
  São Paulo (sa-east-1). Chaves no formato novo: `sb_publishable_…`
  (cliente) e `sb_secret_…` (Worker).
- **Arquivos (e-books)**: Cloudflare R2, bucket PRIVADO. Egress zero.
- **Capas**: bucket público (R2 ou Supabase Storage).
- **E-mail**: Resend (confirmação de compra, link de acesso).
- **Pagamento**: gateway com checkout HOSPEDADO (Mercado Pago ou Asaas).
  Titular pessoa física (CPF). Sem emissão de NF-e no MVP.

Nota Workers: não há `fs`, binários nativos, Express, nem processo de
longa duração. Sem estado em memória entre requests. Jobs = Cron Triggers.
Config = bindings no `wrangler.toml`, não `.env` em runtime.

Guard-rails de Next em Workers (evitam 90% do atrito com o OpenNext):
1. **Nada de dependência Node-only.** Só libs que suportam edge / Web
   APIs. Confirme antes de adotar. `pdf-lib` (marca d'água) passa, é JS
   puro; libs de imagem que chamam binário nativo, não.
2. **`export const runtime = 'edge'`** em toda rota de API, para não cair
   no runtime Node por engano.
3. **Supabase só por HTTP** (`supabase-js`/PostgREST). Nunca driver
   Postgres com conexão persistente — esgota o pool no edge.
Plano B, se o OpenNext atrapalhar numa fatia: SPA React + Worker Hono.
Não é o caminho atual; só a saída de emergência.

## Invariantes de segurança — NÃO violar

1. **Toda tabela tem RLS habilitada.** Nenhuma exceção. Tabela nova sem
   policy = negada por padrão, e isso é o correto.
2. **O cliente usa a chave PUBLISHABLE do Supabase** (`sb_publishable_…`,
   que substitui a antiga `anon`). A chave SECRET (`sb_secret_…`, ex-
   `service_role`) IGNORA a RLS e NUNCA aparece no bundle do front, em
   variável com prefixo `NEXT_PUBLIC_`, nem em log. Só existe no Worker.
3. **Acesso ao e-book só via `entitlements` com status `active`.** Nunca
   liberar download com base no status retornado pelo navegador após o
   checkout. O redirect de sucesso é controlado pelo cliente; não é prova
   de pagamento.
4. **Pedidos, entitlements, downloads e webhook_events só são escritos
   pelo Worker (service_role).** O cliente jamais insere/atualiza essas
   tabelas. Não existe policy de INSERT/UPDATE para o cliente nelas.
5. **O `file_path` do e-book vive só em `product_assets`**, tabela
   admin/Worker. Nunca exponha caminho de arquivo do R2 numa resposta
   pública nem no `products`.
6. **O link de download é signed URL do R2, validade 5–15 min**, gerado
   no Worker DEPOIS de checar entitlement ativo. O arquivo nunca passa
   pelo corpo da função (banda dupla + limite de payload).
7. **Webhook é idempotente e tem assinatura validada.** Antes de
   processar, grava em `webhook_events` (unique gateway+event_id). Id já
   visto = ignora. Assinatura inválida = 401, não processa.
8. **CPF é PII (LGPD).** Base legal = obrigação fiscal + entrega. Não
   exponha em log, URL, nem resposta que não seja do próprio dono ou admin.

## Modelo de dados

Migration em `supabase/migrations/0001_schema_loja_ebooks.sql`. Resumo:

- `products` — metadado público (slug, título, preço em centavos, capa,
  status). Slug é a URL pública do produto (`/p/<slug>`), único, só
  minúscula/número/hífen (constraint no banco).
- `product_assets` — chave privada do arquivo no R2. Admin/Worker só.
- `orders` — pedido. Preço e título CONGELADOS no momento da compra.
  Um pedido = um produto (sem carrinho no MVP).
- `entitlements` — direito de acesso. É o que o download consulta.
  Reembolso revoga aqui sem apagar o pedido.
- `downloads` — log de cada link/baixada. Alimenta o dashboard.
- `webhook_events` — notificações cruas do gateway. Trava de idempotência.
- `admin_users` + `is_admin()` — quem é admin. RPC `admin_dashboard_stats()`
  devolve os 4 números com checagem de admin embutida.

Usuário NÃO é tabela nossa: é `auth.users` do Supabase; só referenciamos o id.

## Fluxos críticos

**Compra → entrega:**
1. Cliente escolhe produto (1 por vez, sem carrinho).
2. Worker cria `orders` (status `pending`) e redireciona ao checkout do
   gateway. Checkout é fora do site.
3. Gateway processa Pix/cartão e chama o webhook.
4. Worker valida assinatura → grava `webhook_events` → se novo e pago:
   atualiza `orders` para `paid`, cria `entitlements` `active`, dispara
   e-mail (Resend) com link mágico de acesso.
5. Cliente entra na área logada, pede download.
6. Worker checa entitlement ativo (e download_limit) → gera signed URL do
   R2 (10 min) → grava `downloads` → devolve a URL.

**Login:** magic link do Supabase Auth. Sem senha, sem cadastro com form,
sem "esqueci a senha".

## Convenções

- Autorização mora no banco (RLS), não em middleware. Sem `[Authorize]`.
- Fala com o Supabase via PostgREST (HTTP) ou Supavisor (transaction mode).
  NUNCA conexão direta persistente do Worker (esgota o pool).
- Validação nas bordas com Zod.
- Query tipada: Drizzle ou Kysely (Prisma sofre no edge).
- Migrations = SQL versionado pelo CLI do Supabase.
- Dinheiro sempre em centavos (integer). Nunca float.
- Antes de escrever código de uma fatia, apresente o PLANO e espere OK.

## Design tokens (aprovados pela cliente — direção "Cartilha Serena")

Fontes: **Figtree** (display/títulos/UI) e **Karla** (leitura). Sem terceira.

```css
:root {
  /* cor */
  --c-bg:#F7F4EE; --c-surface:#DDE4D8; --c-surface-strong:#CFD8C9;
  --c-text:#2F332E; --c-text-2:#4C534A; --c-text-3:#6E756B;
  --c-accent:#D98A45; --c-accent-hover:#C97932; --c-accent-press:#B96C28;
  --c-on-accent:#2A1C0E; --c-border:#DDE4D8; --c-focus:#2F332E;
  --c-success:#5F7F5A; --c-error:#9E4436;
  /* tipografia */
  --f-display:"Figtree",system-ui,sans-serif;
  --f-text:"Karla",system-ui,sans-serif;
  --fs-display:clamp(2.5rem,5.2vw,4.125rem); --lh-display:1.02;
  --fs-h1:2.25rem;      --lh-h1:1.1;
  --fs-h2:1.1875rem;    --lh-h2:1.3;
  --fs-body-lg:clamp(1rem,1.6vw,1.25rem); --lh-body:1.65;
  --fs-body:0.9375rem;  --lh-body-sm:1.6;
  --fs-caption:0.8125rem; --lh-caption:1.55;
  --fs-label:0.75rem;  --ls-label:0.14em;
  --tracking-display:-0.03em;
  /* espaço (base 4px) */
  --s-1:4px; --s-2:8px; --s-3:12px; --s-4:16px; --s-5:24px;
  --s-6:32px; --s-7:48px; --s-8:64px; --s-9:80px;
  /* forma */
  --r-pill:999px; --r-lg:26px; --r-md:14px; --r-sm:8px; --r-round:50%;
  --border:2px solid var(--c-border);
  --shadow:none;   /* profundidade por cor de superfície, não sombra */
  --focus-ring:3px solid var(--c-focus); --focus-offset:3px;
  --ease:180ms cubic-bezier(.2,.7,.3,1);
}
```

Regras da direção (não quebrar):
- Sem sombra/elevação. Hierarquia = `--c-surface` sobre `--c-bg`.
- Um acento só (`--c-accent`, o mel). Não introduza um segundo.
- Bordas 2px, nunca 1px. Sem dark mode. Sem serifada de display.
- Erro/sucesso só em borda e texto, nunca fundo cheio (não alarmar).
- Toque mínimo 48px. Foco visível sempre (anel 3px `--c-text`).
- Copy: sentence case, voz ativa, PT-BR, sem promessa de resultado
  nem antes/depois (código de ética do CFN).

## Fora do MVP (não construir sem pedido explícito)

Cupom, afiliado, carrinho, order bump, recuperação de carrinho, avaliações,
blog, chat, emissão de NF-e, tema escuro, combo de produtos. Suporte =
botão de WhatsApp. `order_items` só volta se houver combo.
