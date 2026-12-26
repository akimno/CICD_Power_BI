# =============================================================================
# validate.ps1 — Controle qualite du projet Power BI (src\) avant deploiement.
#
# Usage :
#   .\scripts\validate.ps1                 # validation complete (env dev)
#   .\scripts\validate.ps1 -Env recette    # verifie les CSV de la recette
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
Section "1/7 Fichiers requis"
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
Section "2/7 Validite des JSON"
$fichiersJson = Get-ChildItem $Src -Recurse -Filter *.json |
    Where-Object { $_.FullName -notmatch '\\\.pbi\\' -and $_.FullName -notmatch '\\\.git\\' }
foreach ($f in $fichiersJson) {
    try   { $null = Get-Content $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json; Ok (Split-Path $f.FullName -Leaf) }
    catch { Echec "$($f.FullName) : $($_.Exception.Message)" }
}

# ------------------------ controle 3 : schemas $schema ----------------------
Section "3/7 URLs de schema"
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
Section "4/7 References croisees"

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
Section "5/7 Import TMDL (moteur tabulaire)"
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
Section "6/7 Source de donnees Lakehouse"
$expr = Get-Content (Join-Path $Src "Report.SemanticModel\definition\expressions.tmdl") -Raw -Encoding UTF8
if ($expr -match '(?s)expression\s+ServeurLakehouse\s*=\s*"([^"]+)"') {
    $serveur = $matches[1]
    if ($serveur -match '\.datawarehouse\.fabric\.microsoft\.com$') {
        Ok "parametre ServeurLakehouse present (endpoint SQL Fabric) : $serveur"
    } else {
        Echec "ServeurLakehouse inattendu (doit finir par .datawarehouse.fabric.microsoft.com) : $serveur"
    }
} else { Echec "parametre ServeurLakehouse introuvable dans expressions.tmdl" }
if ($expr -match '(?s)expression\s+BaseLakehouse\s*=\s*"([^"]+)"') {
    Ok "parametre BaseLakehouse present : $($matches[1])"
} else { Echec "parametre BaseLakehouse introuvable dans expressions.tmdl" }
foreach ($f in @("ventes.csv", "produits.csv", "canaux.csv", "calendrier.csv")) {
    $c = Join-Path $Root "data\$Env\$f"
    if (Test-Path $c -PathType Leaf) { Ok "CSV de l'env '$Env' present : $f" }
    else { Echec "CSV de l'env '$Env' absent : $f" }
}

# ------------------- controle 7 : bonnes pratiques ---------------------------
Section "7/7 Bonnes pratiques Power BI"

# inventaire enrichi des tables : types, visibilite, formats, expressions
$inv = @{}
Get-ChildItem (Join-Path $Src "Report.SemanticModel\definition\tables") -Filter *.tmdl | ForEach-Object {
    $contenuTable = [System.IO.File]::ReadAllText($_.FullName, [System.Text.Encoding]::UTF8)
    $nomTable = $null
    $descTable = $null
    $cols = @{}
    $mes  = @{}
    $curCol = $null
    $curMes = $null
    foreach ($ligne in [System.IO.File]::ReadAllLines($_.FullName, [System.Text.Encoding]::UTF8)) {
        if ($ligne -match '^table\s+(.+?)\s*$') {
            $nomTable = $matches[1].Trim([char]39)
        }
        elseif ($ligne -match "^\tcolumn\s+(.+?)(\s*=.*)?$") {
            $nom = $matches[1].Trim([char]39)
            $curCol = @{ DataType = $null; Calc = (("" + $matches[2]) -ne ""); Cache = $false; SortBy = $null }
            $cols[$nom] = $curCol
            $curMes = $null
        }
        elseif ($ligne -match "^\tmeasure\s+(.+?)\s*=\s*(.*)$") {
            $nom = $matches[1].Trim([char]39)
            $curMes = @{ Expr = $matches[2]; Cache = $false; Format = $null }
            $mes[$nom] = $curMes
            $curCol = $null
        }
        elseif ($ligne -match '^\t\tdataType:\s*(\S+)')     { if ($curCol) { $curCol.DataType = $matches[1] } }
        elseif ($ligne -match '^\t\tformatString:\s*(.*)')  { if ($curCol) { $curCol.Format = $matches[1].Trim([char]34) } elseif ($curMes) { $curMes.Format = $matches[1].Trim([char]34) } }
        elseif ($ligne -match '^\t\tisHidden')              { if ($curCol) { $curCol.Cache = $true } elseif ($curMes) { $curMes.Cache = $true } }
        elseif ($ligne -match '^\t\tsortByColumn:\s*(\S+)') { if ($curCol) { $curCol.SortBy = $matches[1] } }
        elseif ($ligne -match '^\t\tdescription:\s*(.*)')  { if ($curCol) { $curCol.Desc = $matches[1].Trim([char]34) } elseif ($curMes) { $curMes.Desc = $matches[1].Trim([char]34) } }
        elseif ($ligne -match '^\tdescription:\s*(.*)')    { $descTable = $matches[1].Trim([char]34) }
        elseif ($ligne -match '^\t\t\t(.*)' -and $curMes)   { $curMes.Expr += " " + $matches[1] }
    }
    if ($nomTable) { $inv[$nomTable] = @{ Colonnes = $cols; Mesures = $mes; Contenu = $contenuTable; Desc = $descTable } }
}

# 7a. schema en etoile : cardinalite et direction des filtres
$relTxt = [System.IO.File]::ReadAllText((Join-Path $Src "Report.SemanticModel\definition\relationships.tmdl"), [System.Text.Encoding]::UTF8)
$nbRel = ([regex]::Matches($relTxt, '(?m)^relationship\s')).Count
if ($relTxt -match 'manyToMany') { Echec "relation many-to-many presente - utiliser une table de pont (bridge)" }
else { Ok "$nbRel relation(s), cardinalite standard plusieurs-a-un" }
if ($relTxt -match 'bothDirections') { Echec "relation bidirectionnelle presente - single direction recommande" }
else { Ok "filtrage single direction sur toutes les relations" }

$colsRelation = New-Object System.Collections.Generic.HashSet[string]
$estCoteFait  = @{}
foreach ($m in [regex]::Matches($relTxt, '(?m)^fromColumn:\s*(\S+)\.(\S+)\s*$')) {
    $null = $colsRelation.Add("$($m.Groups[1].Value).$($m.Groups[2].Value)")
    $estCoteFait[$m.Groups[1].Value] = $true
}
foreach ($m in [regex]::Matches($relTxt, '(?m)^toColumn:\s*(\S+)\.(\S+)\s*$')) {
    $null = $colsRelation.Add("$($m.Groups[1].Value).$($m.Groups[2].Value)")
}

# 7b. table de dates marquee (une seule, avec colonne cle)
$marquees = @($inv.Keys | Where-Object {
    $inv[$_].Contenu -match '(?m)^\tdataCategory:\s*Time' -and $inv[$_].Contenu -match '(?m)^\t\tisKey'
})
if ($marquees.Count -eq 1) { Ok "table de dates marquee : $($marquees[0])" }
elseif ($marquees.Count -eq 0) { Echec "aucune table marquee comme table de dates (dataCategory Time + colonne cle)" }
else { Echec "plusieurs tables de dates marquees : $($marquees -join ', ')" }

# 7c. auto date/time desactive
$modelTxt = [System.IO.File]::ReadAllText((Join-Path $Src "Report.SemanticModel\definition\model.tmdl"), [System.Text.Encoding]::UTF8)
if ($modelTxt -match '__PBI_TimeIntelligenceEnabled\s*=\s*0') { Ok "Auto Date/Time desactive" }
elseif ($modelTxt -match '__PBI_TimeIntelligenceEnabled\s*=\s*1') { Alerte "Auto Date/Time active : tables calendaires cachees generees pour chaque colonne date - desactiver (__PBI_TimeIntelligenceEnabled = 0)" }
else { Alerte "reglage Auto Date/Time absent du modele - preciser __PBI_TimeIntelligenceEnabled = 0" }

# 7d. colonnes calculees DAX (a eviter, sauf besoin au niveau ligne)
$calc = @($inv.Keys | ForEach-Object { $t = $_; $inv[$t].Colonnes.Keys | Where-Object { $inv[$t].Colonnes[$_].Calc } | ForEach-Object { "$t[$_]" } })
if ($calc.Count -eq 0) { Ok "aucune colonne calculee DAX (transformations en Power Query/source)" }
else { Alerte "colonnes calculees DAX : $($calc -join ', ') - preferer Power Query ou la source" }

# usage croise : visuels + relations + DAX
$refsVisuels = @()
foreach ($v in $visuels) {
    $j = Get-Content $v.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    $refsVisuels += Get-FieldRefs $j
}
$toutDax = ""
foreach ($t in $inv.Keys) { foreach ($m in $inv[$t].Mesures.Keys) { $toutDax += " " + $inv[$t].Mesures[$m].Expr } }

$utilCols = New-Object System.Collections.Generic.HashSet[string]
$utilColsVisuels = New-Object System.Collections.Generic.HashSet[string]
foreach ($r in $refsVisuels) {
    if ($r.Type -eq 'Col') { $null = $utilCols.Add("$($r.Entity).$($r.Prop)"); $null = $utilColsVisuels.Add("$($r.Entity).$($r.Prop)") }
}
foreach ($c in $colsRelation) { $null = $utilCols.Add($c) }
foreach ($m in [regex]::Matches($toutDax, "(\w+)\[([^\]\[]+)\]")) { $null = $utilCols.Add("$($m.Groups[1].Value).$($m.Groups[2].Value)") }
foreach ($t in $inv.Keys) {
    foreach ($c in $inv[$t].Colonnes.Keys) {
        if ($utilCols.Contains("$t.$c") -and $inv[$t].Colonnes[$c].SortBy) { $null = $utilCols.Add("$t.$($inv[$t].Colonnes[$c].SortBy)") }
    }
}

# 7e. colonnes et mesures inutilisees
$colonnesInutilisees = @($inv.Keys | ForEach-Object { $t = $_; $inv[$t].Colonnes.Keys | Where-Object { -not $utilCols.Contains("$t.$_") } | ForEach-Object { "$t[$_]" } })
if ($colonnesInutilisees.Count -eq 0) { Ok "toutes les colonnes sont utilisees (visuel, relation, tri ou DAX)" }
else { Alerte "colonnes inutilisees ($($colonnesInutilisees.Count)) : $($colonnesInutilisees -join ', ') - a supprimer ou masquer" }

$utilMes = New-Object System.Collections.Generic.HashSet[string]
foreach ($r in $refsVisuels) { if ($r.Type -eq 'Mes') { $null = $utilMes.Add($r.Prop) } }
foreach ($m in [regex]::Matches($toutDax, "(?<!\w)\[([^\]\[]+)\]")) { $null = $utilMes.Add($m.Groups[1].Value) }
$mesuresInutilisees = @($inv.Keys | ForEach-Object { $t = $_; $inv[$t].Mesures.Keys | Where-Object { -not $utilMes.Contains($_) } | ForEach-Object { "$t[$_]" } })
if ($mesuresInutilisees.Count -eq 0) { Ok "toutes les mesures sont utilisees" }
else { Alerte "mesures inutilisees ($($mesuresInutilisees.Count)) : $($mesuresInutilisees -join ', ') - a supprimer" }

# 7f. colonnes techniques des relations masquees
$techVisibles = @()
foreach ($ref in $colsRelation) {
    $pt = $ref.Split('.')
    if ($inv.ContainsKey($pt[0]) -and $inv[$pt[0]].Colonnes.ContainsKey($pt[1])) {
        if (-not $inv[$pt[0]].Colonnes[$pt[1]].Cache -and -not $utilColsVisuels.Contains($ref)) { $techVisibles += $ref }
    }
}
if ($techVisibles.Count -eq 0) { Ok "colonnes techniques des relations masquees" }
else { Alerte "colonnes de relation visibles : $($techVisibles -join ', ') - a masquer (isHidden)" }

# 7g. types de donnees explicites
$sansType = @($inv.Keys | ForEach-Object { $t = $_; $inv[$t].Colonnes.Keys | Where-Object { -not $inv[$t].Colonnes[$_].DataType } | ForEach-Object { "$t[$_]" } })
if ($sansType.Count -eq 0) { Ok "toutes les colonnes ont un type explicite" }
else { Echec "colonnes sans type de donnees : $($sansType -join ', ')" }

# 7h. format des mesures
$sansFmt = @($inv.Keys | ForEach-Object { $t = $_; $inv[$t].Mesures.Keys | Where-Object { -not $inv[$t].Mesures[$_].Format } | ForEach-Object { "$t[$_]" } })
$nbMes = ($inv.Values | ForEach-Object { $_.Mesures.Count } | Measure-Object -Sum).Sum
if ($sansFmt.Count -eq 0) { Ok "$nbMes mesures : toutes formatees (EUR, %, nombre...)" }
else { Alerte "mesures sans formatString : $($sansFmt -join ', ')" }

# 7i. antipatterns DAX couteux
$antipat = @()
foreach ($t in $inv.Keys) {
    foreach ($m in $inv[$t].Mesures.Keys) {
        $e = $inv[$t].Mesures[$m].Expr
        if ($e -match 'FILTER\s*\(\s*ALL\s*\(')          { $antipat += "$m : FILTER(ALL(...)) - preferer une dimension ou pre-agreger" }
        elseif ($e -match 'EARLIER\s*\(')                 { $antipat += "$m : EARLIER - remplacer par des variables VAR" }
        elseif ($e -match 'COUNTROWS\s*\(\s*FILTER\s*\(') { $antipat += "$m : COUNTROWS(FILTER(...)) - preferer COUNTX/SUMX" }
        elseif ($e -match '\bSUMX\s*\(' -and $e -match 'RELATED\s*\(') { $antipat += "$m : RELATED dans un iterateur - precalculer en Power Query (impact moyen)" }
    }
}
if ($antipat.Count -eq 0) { Ok "aucun antipattern DAX detecte (FILTER(ALL), EARLIER, COUNTROWS(FILTER))" }
else { Alerte "antipatterns DAX ($($antipat.Count)) :"; $antipat | ForEach-Object { Write-Host "        - $_" -ForegroundColor Yellow } }

# 7j. hierarchie temporelle via la table Date (pas les dates des faits)
$datesFait = @()
foreach ($r in $refsVisuels) {
    if ($r.Type -eq 'Col' -and $estCoteFait.ContainsKey($r.Entity) -and $inv[$r.Entity].Colonnes.ContainsKey($r.Prop) -and $inv[$r.Entity].Colonnes[$r.Prop].DataType -eq 'dateTime') {
        $datesFait += "$($r.Entity).$($r.Prop)"
    }
}
if ($datesFait.Count -eq 0) { Ok "aucune colonne de date des faits bindee dans les visuels (analyse temporelle via la table Date)" }
else { Alerte "colonnes de date des faits utilisees dans les visuels : $($datesFait -join ', ') - passer par la table de dates" }

# 7k. pages de test, vides, par defaut ou dupliquees
$pagesSuspectes = 0
$nomsVus = @{}
foreach ($p in $pagesJson.pageOrder) {
    $dossierPage = Join-Path $Src "Report.Report\definition\pages\$p"
    $pj = Get-Content (Join-Path $dossierPage "page.json") -Raw -Encoding UTF8 | ConvertFrom-Json
    $nom = "$($pj.displayName)"
    $nbVis = (Get-ChildItem $dossierPage -Recurse -Filter visual.json -ErrorAction SilentlyContinue).Count
    $suspect = $false
    if ($nbVis -eq 0) { Alerte "page '$nom' : aucun visuel - page vide ?"; $suspect = $true }
    if (-not $nom) { Alerte "page $p : displayName vide"; $suspect = $true }
    elseif ($nom -match '(?i)^(test|brouillon|copie|draft|temp|debug|sandbox|poc|todo|wip|old|poubelle|a supprimer|page\s*\d+|nouvelle page)') {
        Alerte "page '$nom' : nom de test ou nom par defaut - renommer ou supprimer"; $suspect = $true
    }
    if ($nomsVus.ContainsKey($nom)) { Alerte "displayName duplique : '$nom' (pages $($nomsVus[$nom]) et $p)"; $suspect = $true }
    else { $nomsVus[$nom] = $p }
    if ($pj.visibility -eq 'hidden') { Ok "page '$nom' cachee - verifier que c'est voulu (drill-through, tooltip)" }
    if ($suspect) { $pagesSuspectes++ }
}
if ($pagesSuspectes -eq 0) { Ok "pages : toutes nommees explicitement, sans doublon et remplies" }

# 7l. descriptions des champs (tables, colonnes, mesures)
$sansDescTable = @($inv.Keys | Where-Object { -not $inv[$_].Desc })
$sansDescCol   = @($inv.Keys | ForEach-Object { $t = $_; $inv[$t].Colonnes.Keys | Where-Object { -not $inv[$t].Colonnes[$_].Desc } | ForEach-Object { "$t[$_]" } })
$sansDescMes   = @($inv.Keys | ForEach-Object { $t = $_; $inv[$t].Mesures.Keys | Where-Object { -not $inv[$t].Mesures[$_].Desc } | ForEach-Object { "$t[$_]" } })
$totalChamps   = ($inv.Values | ForEach-Object { 1 + $_.Colonnes.Count + $_.Mesures.Count } | Measure-Object -Sum).Sum
$nbSansDesc    = $sansDescTable.Count + $sansDescCol.Count + $sansDescMes.Count
if ($nbSansDesc -eq 0) { Ok "descriptions presentes sur les $($totalChamps) champs (tables, colonnes, mesures)" }
else {
    Alerte "descriptions manquantes : $($nbSansDesc) champs sur $($totalChamps) - a documenter (Desktop : Proprietes du champ > Description)"
    if ($sansDescTable.Count -gt 0) { Write-Host "        tables   ($($sansDescTable.Count)) : $($sansDescTable -join ', ')" -ForegroundColor Yellow }
    if ($sansDescCol.Count   -gt 0) { Write-Host "        colonnes ($($sansDescCol.Count)) : $($sansDescCol -join ', ')" -ForegroundColor Yellow }
    if ($sansDescMes.Count   -gt 0) { Write-Host "        mesures  ($($sansDescMes.Count)) : $($sansDescMes -join ', ')" -ForegroundColor Yellow }
}

# 7m. etats interactifs persistes (filtres / selections enregistres dans les visuels)
# un rapport sauvegarde avec des selections de segments ou filtres actifs se
# deploie "pre-filtre" pour tous les utilisateurs (piege classique Desktop)
$etatsPersistes = @()
Get-ChildItem (Join-Path $Src "Report.Report\definition\pages") -Recurse -Filter visual.json | ForEach-Object {
    $contenuVisuel = [System.IO.File]::ReadAllText($_.FullName, [System.Text.Encoding]::UTF8)
    if ($contenuVisuel -match '"Where"') { $etatsPersistes += $_.Directory.Name }
}
if ($etatsPersistes.Count -eq 0) { Ok "aucun filtre/selection persiste dans les visuels (etats interactifs propres)" }
else {
    Alerte "etats interactifs persistes ($($etatsPersistes.Count)) : $($etatsPersistes -join ', ') - a effacer avant publication (gomme des segments dans Desktop)"
}

# 7n. types de visuels inconnus (un visualType non natif = visuel casse a l'affichage
# pour l'utilisateur final). Incident d'origine : "donut" pousse au lieu de "donutChart".
$typesNatifs = @(
    "actionButton", "areaChart", "barChart", "card", "clusteredBarChart", "clusteredColumnChart",
    "columnChart", "decompositionTree", "donutChart", "filledMap", "funnel", "gauge",
    "hundredPercentStackedBarChart", "hundredPercentStackedColumnChart", "image", "kpi",
    "keyInfluencers", "lineChart", "lineClusteredColumnComboChart", "lineStackedAreaChart",
    "lineStackedColumnComboChart", "map", "matrix", "multiRowCard", "pieChart", "pivotTable",
    "qnaVisual", "ribbonChart", "scatterChart", "shape", "slicer", "table", "tableEx",
    "textbox", "treeMap", "waterfallChart"
)
$typesInconnus = @()
Get-ChildItem (Join-Path $Src "Report.Report\definition\pages") -Recurse -Filter visual.json | ForEach-Object {
    $contenuVisuel = [System.IO.File]::ReadAllText($_.FullName, [System.Text.Encoding]::UTF8)
    $typeVisuel = ([regex]::Match($contenuVisuel, '"visualType"\s*:\s*"([^"]+)"')).Groups[1].Value
    if ($typeVisuel -and ($typesNatifs -notcontains $typeVisuel) -and ($typeVisuel -notmatch '^[a-zA-Z]+[0-9a-fA-F]{32}$')) {
        $typesInconnus += "$($_.Directory.Name) : $typeVisuel"
    }
}
if ($typesInconnus.Count -eq 0) { Ok "tous les visualType sont des visuels natifs connus" }
else {
    Echec "types de visuels inconnus ($($typesInconnus.Count)) : $($typesInconnus -join ' ; ') - visuel casse a l'affichage (ex : donut au lieu de donutChart). Nouveau type natif legitime ? l'ajouter a la liste du controle 7n."
}

# 7o. mesure liee au role quantitatif attendu (un chart dont la mesure n'est pas
# dans le bon role s'affiche vide : la mesure est "selectionnee" mais jamais rendue).
# Incident d'origine : donut de la page Top Jeux cree via MCP avec la mesure dans le
# role "Values" (valide pour card/table) au lieu de "Y" - donut vide a l'affichage.
$rolesParType = @{
    "donutChart" = @("Y"); "pieChart" = @("Y")
    "barChart" = @("Y"); "columnChart" = @("Y")
    "clusteredBarChart" = @("Y"); "clusteredColumnChart" = @("Y")
    "hundredPercentStackedBarChart" = @("Y"); "hundredPercentStackedColumnChart" = @("Y")
    "areaChart" = @("Y"); "lineChart" = @("Y"); "ribbonChart" = @("Y")
    "funnel" = @("Y"); "gauge" = @("Y"); "waterfallChart" = @("Y"); "treeMap" = @("Y")
    "lineStackedAreaChart" = @("Y"); "lineStackedColumnComboChart" = @("Y")
    "lineClusteredColumnComboChart" = @("Y")
    "scatterChart" = @("X", "Y")
    "card" = @("Values"); "kpi" = @("Values"); "multiRowCard" = @("Values")
    "table" = @("Values"); "tableEx" = @("Values"); "matrix" = @("Values"); "pivotTable" = @("Values")
}
$rolesQuantitatifs = @("X", "Y", "Values")   # roles portant des champs de donnees
$visuelsSansMesure = @(); $rolesInattendus = @(); $agregatsImplicites = @()
Get-ChildItem (Join-Path $Src "Report.Report\definition\pages") -Recurse -Filter visual.json | ForEach-Object {
    $j = Get-Content $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    $typeVisuel = $j.visual.visualType
    if (-not $typeVisuel -or -not $rolesParType.ContainsKey($typeVisuel)) { return }
    $qs = $j.visual.query.queryState
    $id = $_.Directory.Name
    foreach ($role in $rolesParType[$typeVisuel]) {
        $proj = @()
        if ($qs.PSObject.Properties[$role] -and $qs.$role.projections) { $proj = @($qs.$role.projections) }
        if ($proj.Count -eq 0) {
            $visuelsSansMesure += "$id ($typeVisuel) : role '$role' absent ou vide - visuel sans mesure liee"
            continue
        }
        if (@($proj | Where-Object { $_.field.PSObject.Properties['Measure'] }).Count -eq 0) {
            $agregatsImplicites += "$id ($typeVisuel) : role '$role' rempli de colonnes sans mesure explicite"
        }
    }
    # role quantitatif rempli mais non prevu pour ce type (ex : Values sur un donutChart)
    foreach ($prop in $qs.PSObject.Properties) {
        if (($rolesParType[$typeVisuel] -notcontains $prop.Name) -and ($rolesQuantitatifs -contains $prop.Name)) {
            if (@($prop.Value.projections).Count -gt 0) {
                $rolesInattendus += "$id ($typeVisuel) : role '$($prop.Name)' rempli alors qu'on attend $($rolesParType[$typeVisuel] -join '/')"
            }
        }
    }
}
if ($visuelsSansMesure.Count -eq 0) { Ok "tous les visuels quantitatifs ont leur role de mesure rempli (Y/Values selon le type)" }
else {
    Echec "visuels sans mesure liee ($($visuelsSansMesure.Count)) : $($visuelsSansMesure -join ' ; ') - visuel vide a l'affichage. Nouveau type a couvrir ? l'ajouter a la table du controle 7o."
}
if ($rolesInattendus.Count -eq 0) { Ok "aucun role quantitatif inattendu dans les visuels (mesure dans le role prevu par visualType)" }
else {
    Echec "roles quantitatifs inattendus ($($rolesInattendus.Count)) : $($rolesInattendus -join ' ; ') - la mesure ne sera pas affichee (ex : Values sur un chart au lieu de Y)."
}
if ($agregatsImplicites.Count -gt 0) {
    Echec "roles remplis de colonnes sans mesure explicite ($($agregatsImplicites.Count)) : $($agregatsImplicites -join ' ; ') - agregation implicite (somme par defaut) : creer une mesure DAX explicite et la binder au visuel"
}

# --------------------------------- bilan -------------------------------------
Write-Host ""
if ($Erreurs -eq 0) {
    Write-Host "VALIDATION REUSSIE ($($Alertes) alerte(s))" -ForegroundColor Green
    exit 0
} else {
    Write-Host "VALIDATION ECHOUEE : $Erreurs erreur(s), $($Alertes) alerte(s)" -ForegroundColor Red
    exit 1
}
