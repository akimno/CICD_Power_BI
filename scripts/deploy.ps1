# =============================================================================
# deploy.ps1 — Deploie src\ vers deploy\<env>\ avec la source de donnees cible.
#
# Usage :
#   .\scripts\deploy.ps1 -Env dev       # deploye dev  (CA attendu ~156 719 EUR)
#   .\scripts\deploy.ps1 -Env recette   # recette (CA attendu ~1 614 813 EUR)
#   .\scripts\deploy.ps1 -Env prod      # prod    (CA attendu ~15 722 600 EUR)
#
# Etapes :
#   1. validation de src\ (validate.ps1 — refus => arret, rien n'est deploie)
#   2. copie neuve de src\ vers deploy\<env>\ (purge prealable, jamais de patch)
#   3. purge du cache .pbi (sinon Desktop restaure un ancien modele)
#   4. reecriture du parametre ServeurLakehouse vers le lakehouse de l'env cible
#   5. re-validation du livrable deploie
# =============================================================================
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("dev", "recette", "prod")]
    [string]$Env,

    [string]$Root = ""
)

$ErrorActionPreference = "Stop"

# racine du repo : robuste meme quand $PSScriptRoot est vide (-File relatif, PS 5.1)
if (-not $Root) {
    $dirScript = if ($PSScriptRoot) { $PSScriptRoot }
                 elseif ($MyInvocation.MyCommand.Path) { Split-Path -Parent $MyInvocation.MyCommand.Path }
                 else { (Get-Location).Path }
    $Root = Split-Path -Parent $dirScript
}

function Ok2 ($m) { Write-Host "  OK  $m" -ForegroundColor Green }

$caAttendu = @{
    dev     = "156 719 EUR (490 lignes)"
    recette = "1 614 813 EUR (5 113 lignes)"
    prod    = "15 722 600 EUR (50 078 lignes)"
}

# endpoint SQL analytique du lakehouse de chaque environnement
# (recette/prod : a renseigner quand leurs workspaces existeront)
$serveurs = @{
    dev     = "ifqbqzjr2mfunjsgdg3sov3pfe-2eoc2vlyxkauvo4hv4bjdn3h4m.datawarehouse.fabric.microsoft.com"
    recette = "ifqbqzjr2mfunjsgdg3sov3pfe-bbj3u2tsr2oe3jukv64s7zjwju.datawarehouse.fabric.microsoft.com"
    prod    = "ifqbqzjr2mfunjsgdg3sov3pfe-b2khczqnnumujm6o5bpfhevgxu.datawarehouse.fabric.microsoft.com"
}

# --------------------- 1. validation de la source ---------------------------
Write-Host "=== [1/5] Validation de src\ ===" -ForegroundColor Cyan
$validate = Join-Path $PSScriptRoot "validate.ps1"
& powershell -NoProfile -ExecutionPolicy Bypass -File $validate -Root $Root -Env $Env
if ($LASTEXITCODE -ne 0) {
    Write-Host "`nDEPLOIEMENT ANNULE : la validation de src\ a echoue (rien n'a ete deploie)" -ForegroundColor Red
    exit 1
}

# --------------------- 2. copie neuve vers la cible -------------------------
Write-Host "`n=== [2/5] Copie de src\ vers deploy\$Env\ ===" -ForegroundColor Cyan
$cible = Join-Path $Root "deploy\$Env"
$csvManquants = @("ventes.csv", "produits.csv", "canaux.csv", "calendrier.csv") |
    Where-Object { -not (Test-Path (Join-Path $Root "data\$Env\$_") -PathType Leaf) }
if ($csvManquants) {
    Write-Host "DEPLOIEMENT ANNULE : CSV absents dans data\$Env : $($csvManquants -join ', ')" -ForegroundColor Red
    exit 1
}
if (Test-Path $cible) { Remove-Item $cible -Recurse -Force }   # deploiement = toujours neuf
New-Item -ItemType Directory -Force $cible | Out-Null
Copy-Item "$Root\src\*" $cible -Recurse -Force
Ok2 "copie effectuee"

# --------------------- 3. purge du cache et des fichiers locaux -------------
Remove-Item "$cible\Report.SemanticModel\.pbi" -Recurse -Force -ErrorAction SilentlyContinue
Ok2 "cache .pbi purge (Desktop reconstruira le modele depuis les TMDL)"

# --------------------- 4. parametrage de la source cible --------------------
$serveurEnv = $serveurs[$Env]
if (-not $serveurEnv) {
    Write-Host "DEPLOIEMENT ANNULE : endpoint SQL du lakehouse de l'environnement $Env non renseigne dans deploy.ps1 (variable serveurs) - creer d'abord le workspace et le lakehouse de cet environnement" -ForegroundColor Red
    exit 1
}
Write-Host "`n=== [4/5] Parametrage ServeurLakehouse -> $serveurEnv ===" -ForegroundColor Cyan
$fichierExpr = Join-Path $cible "Report.SemanticModel\definition\expressions.tmdl"
$contenu = [System.IO.File]::ReadAllText($fichierExpr, [System.Text.Encoding]::UTF8)
if ($contenu -notmatch '(?s)expression\s+ServeurLakehouse\s*=\s*"') {
    Write-Host "DEPLOIEMENT ANNULE : parametre ServeurLakehouse introuvable dans le livrable" -ForegroundColor Red
    exit 1
}
$nouveau = $contenu -replace '(?s)(expression\s+ServeurLakehouse\s*=\s*)"[^"]*"', ('${1}"' + $serveurEnv + '"')
[System.IO.File]::WriteAllText($fichierExpr, $nouveau, (New-Object System.Text.UTF8Encoding($false)))
Ok2 "ServeurLakehouse reecrit"

# --------------------- 5. re-validation du livrable -------------------------
Write-Host "`n=== [5/5] Re-validation du livrable deploy\$Env\ ===" -ForegroundColor Cyan
& powershell -NoProfile -ExecutionPolicy Bypass -File $validate -Root $Root -SrcPath "deploy\$Env" -Env $Env
if ($LASTEXITCODE -ne 0) {
    Write-Host "`nDEPLOIEMENT ANNULE : le livrable deploye est invalide" -ForegroundColor Red
    exit 1
}

# ------------------------------- bilan ---------------------------------------
Write-Host ""
Write-Host "DEPLOIEMENT $Env REUSSI" -ForegroundColor Green
Write-Host "  livrable    : $cible\Report.pbip"
Write-Host "  source      : lakehouse $serveurEnv"
Write-Host "  CA attendu  : $($caAttendu[$Env])"
exit 0
