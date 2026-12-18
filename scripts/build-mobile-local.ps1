<#
=====================================================================================
 À LANCER SUR LE PC WINDOWS DE JOYCE (PowerShell), PAS sur le VPS.

 Build Android signé (AAB) en local, quand GitHub Actions est bloqué. Refait ce que font
 les workflows build-release.yml / release-android.yml des dépôts mobiles, sans l'envoi
 automatique à Google Play : l'AAB est à déposer à la main dans la Play Console.

 Exemples :
   .\build-mobile-local.ps1 -App gaia        -Dossier C:\...\Gaia-mobile        -BuildName 1.0.3 -BuildNumber 42
   .\build-mobile-local.ps1 -App lovelist    -Dossier C:\...\LoveList\mobile    -BuildName 1.2.0 -BuildNumber 57
   .\build-mobile-local.ps1 -App cmicrolocks -Dossier C:\...\CMicrolocks\client -BuildName 2.1.0 -BuildNumber 30

 BuildNumber : doit être PLUS GRAND que le dernier code de version envoyé sur Google Play
 (Play Console > l'appli > Explorateur d'App Bundle). Sinon Google refuse le fichier.

 Prérequis sur le PC : Flutter 3.38.7 (version figée des workflows), Java 17 (21 pour
 LoveList), et dans le dossier du projet android\key.properties + le keystore d'upload
 (pour CMicrolocks aussi android\app\google-services.json). Ces fichiers ne sont jamais
 commités : ce sont les mêmes valeurs que les secrets ANDROID_* du dépôt GitHub.
=====================================================================================
#>
param(
  [Parameter(Mandatory)][ValidateSet('gaia', 'lovelist', 'cmicrolocks')][string]$App,
  [Parameter(Mandatory)][string]$Dossier,
  [Parameter(Mandatory)][string]$BuildName,
  [Parameter(Mandatory)][int]$BuildNumber,
  [string]$Branche = 'main',
  # CMicrolocks : valeurs des variables GitHub API_BASE_URL / API_MEDIA_ORIGIN du dépôt (à vérifier).
  [string]$CmicrolocksApiBaseUrl = 'https://api.cmicrolocks.fr/api',
  [string]$CmicrolocksMediaOrigin = 'https://api.cmicrolocks.fr',
  [switch]$SansTests
)
$ErrorActionPreference = 'Stop'

function Stop-Build($msg) { Write-Host "ERREUR : $msg" -ForegroundColor Red; exit 1 }

if (-not (Test-Path $Dossier)) { Stop-Build "Dossier introuvable : $Dossier" }
Set-Location $Dossier
if (-not (Test-Path 'pubspec.yaml')) { Stop-Build "pubspec.yaml absent : ce n'est pas le dossier du projet Flutter." }
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) { Stop-Build 'flutter introuvable dans le PATH.' }
if (-not (Test-Path 'android\key.properties')) { Stop-Build 'android\key.properties absent : le build ne serait pas signé avec la clé d''upload.' }
if ($App -eq 'cmicrolocks' -and -not (Test-Path 'android\app\google-services.json')) { Stop-Build 'android\app\google-services.json absent.' }

$fv = (flutter --version | Select-Object -First 1)
Write-Host "Flutter : $fv"
if ($fv -notmatch '3\.38\.7') { Write-Host 'Attention : les workflows utilisent Flutter 3.38.7.' -ForegroundColor Yellow }

# Code à jour sur la bonne branche (refuse s'il reste des modifications locales).
if (git status --porcelain --untracked-files=no) { Stop-Build 'Modifications locales non commitées : les ranger avant le build.' }
git fetch origin $Branche
git checkout $Branche
git pull --ff-only origin $Branche
if ($LASTEXITCODE -ne 0) { Stop-Build "git pull impossible sur $Branche." }
Write-Host "Commit : $(git log -1 --format='%h %s')"

flutter pub get
if ($LASTEXITCODE -ne 0) { Stop-Build 'flutter pub get en échec.' }
if (-not $SansTests) { flutter test; if ($LASTEXITCODE -ne 0) { Stop-Build 'Tests en échec.' } }

$flutterArgs = @('build', 'appbundle', '--release', "--build-name=$BuildName", "--build-number=$BuildNumber")
switch ($App) {
  'gaia'        { $flutterArgs += @('--flavor', 'prod', '-t', 'lib/main_prod.dart') }
  'lovelist'    { $flutterArgs += '--dart-define=API_URL=https://api.lovelist.shop' }
  'cmicrolocks' { $flutterArgs += @("--dart-define=API_BASE_URL=$CmicrolocksApiBaseUrl", "--dart-define=API_MEDIA_ORIGIN=$CmicrolocksMediaOrigin") }
}
Write-Host "flutter $($flutterArgs -join ' ')"
& flutter @flutterArgs
if ($LASTEXITCODE -ne 0) { Stop-Build 'Build en échec.' }

$aab = Get-ChildItem -Recurse -Filter *.aab 'build\app\outputs\bundle' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
Write-Host "AAB prêt : $($aab.FullName)" -ForegroundColor Green
Write-Host 'À déposer dans Play Console > Tests > Test interne > Créer une release.'
