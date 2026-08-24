-- ============================================================
-- Migration 0002 — adiciona slug em products
-- Aplicada após o 0001 já ter sido rodado no banco.
-- ============================================================
--
-- CASO A tabela products esteja VAZIA (padrão neste ponto do projeto),
-- este arquivo roda inteiro sem ajuste.
--
-- CASO já existam produtos, o "set not null" no fim vai falhar enquanto
-- houver linha sem slug. Preencha o slug das linhas existentes antes
-- (veja o bloco comentado) e então rode a linha final.
-- ============================================================

-- 1. coluna slug, única. Criada permitindo null para não quebrar caso
--    já existam linhas; o not null vem no passo 3.
alter table public.products
  add column if not exists slug text unique;

-- 2. formato do slug: só minúscula, número e hífen (evita URL quebrada)
alter table public.products
  add constraint products_slug_format
  check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$');

-- 2b. (SÓ se já houver produtos) preencha o slug de cada um antes do passo 3.
--     Exemplo:
-- update public.products set slug = 'introducao-alimentar'
--   where id = 'COLE-AQUI-O-UUID';

-- 3. torna o slug obrigatório
alter table public.products
  alter column slug set not null;
