# =============================================================================
# validate.ps1 — Controle qualite du projet Power BI (src\) avant deploiement.
#
# Usage :
#   .\scripts\validate.ps1                 # validation complete (env dev)
#   .\scripts\validate.ps1 -Env recette    # verifie l'Excel de la recette
#   .\scripts\validate.ps1 -SkipTmdl       # controle rapide (JSON/references)
#
# Codes de sortie : 0 = OK, 1 = echec (exploite par deploy.ps1 et GitHub Actions)
# =============================================================================
param(
    [string]$Root    = "",
    [string]$SrcPath = "src",
    [string]$Env     = "dev",
    [switch]$SkipTmdl
)

$ErrorActionPreference = "Stop"

# racine du repo : robuste meme quand $PSScriptRoot est vide (-File relatif, PS 5.1)
if (-not $Root) {
    $dirScript = if ($PSScriptRoot) { $PSScriptRoot }
                 elseif ($MyInvocation.MyCommand.Path) { Split-Path -Parent $MyInvocation.MyCommand.Path }
                 else { (Get-Location).Path }
    $Root = Split-Path -Parent $dirScript
}
$Src = Join-Path $Root $SrcPath
$script:Erreurs   = 0
$script:Alertes   = 0

# ----------------------------- utilitaires ----------------------------------
function Ok      ($m) { Write-Host "  OK    $m" -ForegroundColor Green }
function Echec   ($m) { Write-Host "  ECHEC $m" -ForegroundColor Red;   $script:Erreurs++ }
function Alerte  ($m) { Write-Host "  ATT   $m" -ForegroundColor Yellow; $script:Alertes++ }
function Section ($m) { Write-Host "`n[$m]" -ForegroundColor Cyan }

# ------------------------- controle 1 : fichiers ----------------------------
Section "1/6 Fichiers requis"
$requis = @(
    "Report.pbip",
    "Report.Report\definition.pbir",
    "Report.Report\.platform",
    "Report.Report\definition\report.json",
    "Report.Report\definition\version.json",
    "Report.Report\definition\pages\pages.json",
    "Report.SemanticModel\definition.pbism",
    "Report.SemanticModel\.platform",
    "Report.SemanticModel\definition\database.tmdl",
    "Report.SemanticModel\definition\model.tmdl",
    "Report.SemanticModel\definition\expressions.tmdl",
    "Report.SemanticModel\definition\relationships.tmdl"
)
foreach ($r in $requis) {
    if (Test-Path (Join-Path $Src $r)) { Ok $r } else { Echec "manquant : $r" }
}
if (-not (Get-ChildItem (Join-Path $Src "Report.SemanticModel\definition\tables") -Filter *.tmdl -ErrorAction SilentlyContinue)) {
    Echec "aucune table TMDL dans Report.SemanticModel\definition\tables"
} else {
    Ok "tables TMDL presentes"
}

# --------------------------- controle 2 : JSON ------------------------------
Section "2/6 Validite des JSON"
$fichiersJson = Get-ChildItem $Src -Recurse -Filter *.json |
    Where-Object { $_.FullName -notmatch '\\\.pbi\\' -and $_.FullName -notmatch '\\\.git\\' }
foreach ($f in $fichiersJson) {
    try   { $null = Get-Content $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json; Ok (Split-Path $f.FullName -Leaf) }
    catch { Echec "$($f.FullName) : $($_.Exception.Message)" }
}

# ------------------------ controle 3 : schemas $schema ----------------------
Section "3/6 URLs de schema"
$motifSchema = '^https://developer\.microsoft\.com/json-schemas/fabric/[A-Za-z0-9\-]+(/[A-Za-z0-9\-]+)*/\d+\.\d+\.\d+/schema(-embedded)?\.json$'
foreach ($f in $fichiersJson) {
    try {
        $j = Get-Content $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        $s = $j.'$schema'
        if ($s) {
            if ($s -match $motifSchema) { Ok $s } else { Echec "$($f.Name) : schema non conforme : $s" }
        }
    } catch { Echec "$($f.FullName) : illisible" }
}

# --------------------- controle 4 : references croisees ---------------------
Section "4/6 References croisees"

# 4a. pbip -> dossier du rapport ; pbir -> dossier du modele
$pbip = Get-Content (Join-Path $Src "Report.pbip") -Raw -Encoding UTF8 | ConvertFrom-Json
$cheminRapport = $pbip.artifacts[0].report.path
if (Test-Path (Join-Path $Src $cheminRapport)) { Ok "pbip -> $cheminRapport" }
else { Echec "pbip pointe vers un dossier absent : $cheminRapport" }

$pbir = Get-Content (Join-Path $Src "Report.Report\definition.pbir") -Raw -Encoding UTF8 | ConvertFrom-Json
$cheminModele = $pbir.datasetReference.byPath.path -replace '^\.\.[/\\]', ''
if (Test-Path (Join-Path $Src $cheminModele)) { Ok "pbir -> $cheminModele" }
else { Echec "pbir pointe vers un dossier absent : $($pbir.datasetReference.byPath.path)" }

# 4b. inventaire du modele (tables / colonnes / mesures) depuis les TMDL
$modeles = @{}
Get-ChildItem (Join-Path $Src "Report.SemanticModel\definition\tables") -Filter *.tmdl | ForEach-Object {
    $table = $null
    $cols  = New-Object System.Collections.Generic.HashSet[string]
    $mes   = New-Object System.Collections.Generic.HashSet[string]
    Get-Content $_.FullName -Encoding UTF8 | ForEach-Object {
        $ligne = $_
        if ($ligne -match '^table\s+(.+?)\s*$')            { $table = ($matches[1].Trim("'")) }
        elseif ($ligne -match "^\tcolumn\s+(.+?)(\s+.*)?$") { $null = $cols.Add(($matches[1].Trim([char]39).Trim([char]34))) }
        elseif ($ligne -match "^\tmeasure\s+(.+?)\s*=")     { $null = $mes.Add(($matches[1].Trim([char]39).Trim([char]34))) }
    }
    if ($table) { $modeles[$table] = @{ Colonnes = $cols; Mesures = $mes } }
}
$modeles.Keys | ForEach-Object { Ok "modele : $_ ($($modeles[$_].Colonnes.Count) colonnes, $($modeles[$_].Mesures.Count) mesures)" }

# 4c. pages declares <-> dossiers ; visuels dans chaque page
$pagesJson = Get-Content (Join-Path $Src "Report.Report\definition\pages\pages.json") -Raw -Encoding UTF8 | ConvertFrom-Json
$dossiersPages = Get-ChildItem (Join-Path $Src "Report.Report\definition\pages") -Directory |
    Where-Object { $_.Name -ne 'visuals' } | Select-Object -ExpandProperty Name
foreach ($p in $pagesJson.pageOrder) {
    if ($dossiersPages -contains $p) {
        $pj = Get-Content (Join-Path $Src "Report.Report\definition\pages\$p\page.json") -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($pj.name -eq $p) { Ok "page $p ($($pj.displayName))" } else { Echec "page.json de $p a name=$($pj.name)" }
    } else { Echec "pages.json declare $p mais le dossier n'existe pas" }
}
foreach ($d in $dossiersPages) {
    if ($pagesJson.pageOrder -notcontains $d) { Echec "dossier de page orphelin (non declare) : $d" }
}

# 4d. bindings des visuels -> inventaire du modele
function Get-FieldRefs($node) {
    $refs = @()
    if ($null -eq $node) { return $refs }
    if ($node -is [System.Management.Automation.PSCustomObject]) {
        if ($node.PSObject.Properties['field'] -and $node.field) {
            $f = $node.field
            if ($f.PSObject.Properties['Column']) {
                $refs += [pscustomobject]@{ Type='Col';  Entity=$f.Column.Expression.SourceRef.Entity; Prop=$f.Column.Property }
            }
            if ($f.PSObject.Properties['Measure']) {
                $refs += [pscustomobject]@{ Type='Mes'; Entity=$f.Measure.Expression.SourceRef.Entity; Prop=$f.Measure.Property }
            }
        }
        foreach ($p in $node.PSObject.Properties) { $refs += Get-FieldRefs $p.Value }
    } elseif ($node -is [System.Collections.IEnumerable] -and $node -isnot [string]) {
        foreach ($i in $node) { $refs += Get-FieldRefs $i }
    }
    return $refs
}
$visuels = Get-ChildItem (Join-Path $Src "Report.Report\definition\pages") -Recurse -Filter visual.json
$bindingsNuls = 0
foreach ($v in $visuels) {
    $j = Get-Content $v.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($j.name -ne $v.Directory.Name) { Echec "$($v.FullName) : name ($($j.name)) != dossier ($($v.Directory.Name))" }
    foreach ($ref in Get-FieldRefs $j) {
        if (-not $modeles.ContainsKey($ref.Entity)) {
            Echec "$($v.Directory.Parent.Name)\$($v.Directory.Name) : table inconnue '$($ref.Entity)'"; $bindingsNuls++
        } elseif ($ref.Type -eq 'Col' -and -not $modeles[$ref.Entity].Colonnes.Contains($ref.Prop)) {
            Echec "$($v.Directory.Parent.Name)\$($v.Directory.Name) : colonne inconnue $($ref.Entity).[$($ref.Prop)]"; $bindingsNuls++
        } elseif ($ref.Type -eq 'Mes' -and -not $modeles[$ref.Entity].Mesures.Contains($ref.Prop)) {
            Echec "$($v.Directory.Parent.Name)\$($v.Directory.Name) : mesure inconnue $($ref.Entity).[$($ref.Prop)]"; $bindingsNuls++
        }
    }
}
if ($bindingsNuls -eq 0) { Ok "$($visuels.Count) visuels : tous les bindings resolus" }

# ------------------------ controle 5 : import TMDL --------------------------
Section "5/6 Import TMDL (moteur tabulaire)"
if ($SkipTmdl) {
    Alerte "controle ignore (-SkipTmdl)"
} else {
    $te = $env:TABULAR_EDITOR_PATH
    if (-not $te) { $te = try { (Get-Command TabularEditor.exe -ErrorAction Stop).Source } catch { $null } }
    if ($te) {
        # Tabular Editor 2 CLI : ouvre le dossier TMDL et rapporte les erreurs de deserialisation
        $dossierTmdl = Join-Path $Src "Report.SemanticModel\definition"
        $sortie = & $te $dossierTmdl -B 2>&1 | Out-String
        if ($LASTEXITCODE -eq 0) { Ok "import TMDL reussi (Tabular Editor)" }
        else { Echec "import TMDL : $sortie" }
    } else {
        Alerte "moteur TOM externe indisponible (TABULAR_EDITOR_PATH) - controler via la passerelle MCP en local"
    }
}

# ---------------------- controle 6 : source de donnees ----------------------
Section "6/6 Source de donnees Excel"
$expr = Get-Content (Join-Path $Src "Report.SemanticModel\definition\expressions.tmdl") -Raw -Encoding UTF8
if ($expr -match '(?s)expression\s+DataFilePath\s*=\s*"([^"]+)"') {
    $cheminExcel = $matches[1]
    if (Test-Path $cheminExcel -PathType Leaf) {
        Ok "Excel du modele present : $cheminExcel"
        # feuilles attendues, lues directement dans le zip xlsx (sans Excel)
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        try {
            $zip = [System.IO.Compression.ZipFile]::OpenRead($cheminExcel)
            try {
                $entree = $zip.GetEntry("xl/workbook.xml")
                $lecteur = New-Object System.IO.StreamReader($entree.Open(), [System.Text.Encoding]::UTF8)
                $xml = $lecteur.ReadToEnd(); $lecteur.Close()
                $feuilles = [regex]::Matches($xml, '<sheet [^>]*name="([^"]+)"') | ForEach-Object { $_.Groups[1].Value }
                foreach ($f in @("Ventes", "Produits", "Canaux", "Calendrier")) {
                    if ($feuilles -contains $f) { Ok "feuille $f" } else { Echec "feuille absente : $f" }
                }
            } finally { $zip.Dispose() }
        } catch { Echec "classeur illisible : $($_.Exception.Message)" }
    } else {
        Echec "Excel introuvable : $cheminExcel"
    }
} else {
    Echec "parametre DataFilePath introuvable dans expressions.tmdl"
}
$excelEnv = Join-Path $Root "data\$Env\ventes.xlsx"
if (Test-Path $excelEnv) { Ok "Excel de l'env '$Env' present : $excelEnv" }
else { Echec "Excel de l'env '$Env' absent : $excelEnv" }

# --------------------------------- bilan -------------------------------------
Write-Host ""
if ($Erreurs -eq 0) {
    Write-Host "VALIDATION REUSSIE ($($Alertes) alerte(s))" -ForegroundColor Green
    exit 0
} else {
    Write-Host "VALIDATION ECHOUEE : $Erreurs erreur(s), $($Alertes) alerte(s)" -ForegroundColor Red
    exit 1
}
