# ============================================================
# setup-projeto.ps1  —  ebook-store
# ------------------------------------------------------------
# O QUE ESTE SCRIPT FAZ:
#   Cria SÓ os arquivos e pastas que são NOSSOS (migrations do
#   Supabase, .env.local, .gitignore, pasta de docs) e move o
#   CLAUDE.md e os SQL para os lugares certos.
#
# O QUE ESTE SCRIPT NÃO FAZ (de propósito):
#   NÃO cria o esqueleto do Next.js. Isso é feito pelo
#   `create-next-app`, que precisa de uma pasta limpa. Rodar
#   este script ANTES do create-next-app atrapalha o gerador.
#
# ORDEM CORRETA:
#   1. Crie a app Next primeiro (Fatia 1, via Claude Code ou):
#        npx create-next-app@latest ebook-store --typescript --app --src-dir --eslint
#   2. Coloque nesta MESMA pasta ebook-store os arquivos baixados:
#        CLAUDE.md, 0001_schema_loja_ebooks.sql, 0002_add_slug.sql
#   3. Abra o PowerShell dentro de ebook-store e rode:
#        .\setup-projeto.ps1
# ============================================================

$ErrorActionPreference = "Stop"

# --- confere que estamos dentro de um projeto Next já criado ---
if (-not (Test-Path ".\package.json")) {
    Write-Host "ERRO: nao encontrei package.json aqui." -ForegroundColor Red
    Write-Host "Rode este script DENTRO da pasta ebook-store, depois de criar a app Next." -ForegroundColor Red
    exit 1
}

Write-Host "Preparando estrutura do projeto ebook-store..." -ForegroundColor Cyan

# --- pastas nossas ---
$pastas = @(
    "supabase",
    "supabase\migrations",
    "docs"
)
foreach ($p in $pastas) {
    if (-not (Test-Path $p)) {
        New-Item -ItemType Directory -Path $p | Out-Null
        Write-Host "  criada pasta: $p" -ForegroundColor Green
    } else {
        Write-Host "  ja existe:    $p" -ForegroundColor DarkGray
    }
}

# --- mover as migrations para supabase\migrations (se estiverem soltas na raiz) ---
$migracoes = @("0001_schema_loja_ebooks.sql", "0002_add_slug.sql")
foreach ($m in $migracoes) {
    if (Test-Path ".\$m") {
        Move-Item ".\$m" ".\supabase\migrations\$m" -Force
        Write-Host "  movida:       $m -> supabase\migrations\" -ForegroundColor Green
    } elseif (Test-Path ".\supabase\migrations\$m") {
        Write-Host "  ja no lugar:  supabase\migrations\$m" -ForegroundColor DarkGray
    } else {
        Write-Host "  AVISO: nao achei $m para mover (coloque na pasta e rode de novo)" -ForegroundColor Yellow
    }
}

# --- CLAUDE.md deve ficar na raiz ---
if (Test-Path ".\CLAUDE.md") {
    Write-Host "  ok:           CLAUDE.md na raiz" -ForegroundColor Green
} else {
    Write-Host "  AVISO: CLAUDE.md nao esta na raiz. Coloque-o aqui." -ForegroundColor Yellow
}

# --- seed.sql placeholder (o Claude Code preenche na Fatia 1) ---
$seedPath = ".\supabase\seed.sql"
if (-not (Test-Path $seedPath)) {
    @"
-- seed.sql — produtos de exemplo para desenvolvimento.
-- Preenchido na Fatia 1. Slug so aceita minuscula/numero/hifen.
-- Exemplo:
-- insert into public.products (slug, title, subtitle, price_cents, status)
-- values ('introducao-alimentar', 'Introducao Alimentar',
--         'Ajude seu filho a comer bem', 5000, 'published');
"@ | Set-Content -Path $seedPath -Encoding UTF8
    Write-Host "  criado:       supabase\seed.sql (placeholder)" -ForegroundColor Green
}

# --- .env.local (NAO committar) ---
$envPath = ".\.env.local"
if (-not (Test-Path $envPath)) {
    @"
# Desenvolvimento local. NAO committar este arquivo.
# Pegue os valores em: Supabase > Settings > API Keys
NEXT_PUBLIC_SUPABASE_URL=https://SEU-PROJETO.supabase.co
NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY=sb_publishable_xxxxxxxx
"@ | Set-Content -Path $envPath -Encoding UTF8
    Write-Host "  criado:       .env.local (preencha os valores)" -ForegroundColor Green
} else {
    Write-Host "  ja existe:    .env.local (nao sobrescrito)" -ForegroundColor DarkGray
}

# --- garantir que arquivos sensiveis estao no .gitignore ---
$giPath = ".\.gitignore"
$linhasGi = @(".env.local", ".env*.local", ".dev.vars", ".wrangler/")
if (-not (Test-Path $giPath)) { New-Item -ItemType File -Path $giPath | Out-Null }
$conteudoGi = Get-Content $giPath -Raw -ErrorAction SilentlyContinue
foreach ($linha in $linhasGi) {
    if ($conteudoGi -notmatch [regex]::Escape($linha)) {
        Add-Content -Path $giPath -Value $linha
        Write-Host "  gitignore +:  $linha" -ForegroundColor Green
    }
}

Write-Host ""
Write-Host "Pronto. Proximos passos manuais:" -ForegroundColor Cyan
Write-Host "  1. Edite .env.local com a URL e a publishable key reais." -ForegroundColor White
Write-Host "  2. git init; git add .; git commit -m 'setup inicial'  (antes de gerar codigo)." -ForegroundColor White
Write-Host "  3. Cole o prompt da Fatia 1 no Claude Code e peca o PLANO." -ForegroundColor White
