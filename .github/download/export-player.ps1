param([Parameter(Mandatory)][string]$OutputDirectory)

$ErrorActionPreference = 'Stop'
$repository = 'Xset35/RISEN-Modpack'
$api = "https://api.github.com/repos/$repository/releases"
$headers = @{ 'User-Agent' = 'RISEN-website-download' }
if ($env:GITHUB_TOKEN) { $headers.Authorization = "Bearer $env:GITHUB_TOKEN" }

# Modpack releases and launcher prereleases share a repository.
$latest = $null
$page = 1
do {
    $releases = Invoke-RestMethod -Uri ("${api}?per_page=100&page=$page") -Headers $headers
    foreach ($release in $releases) {
        if ($release.draft -or $release.tag_name -cnotmatch '^launcher-v(\d+\.\d+\.\d+)$') { continue }
        $candidate = [version]$Matches[1]
        if ($null -eq $latest -or $candidate -gt $latest) { $latest = $candidate }
    }
    $page++
} while ($releases.Count -eq 100)
if ($null -eq $latest) { throw 'No published launcher release found.' }

$version = $latest.ToString()
$releaseUrl = "https://github.com/$repository/releases/download/launcher-v$version"
$envelope = Invoke-RestMethod -Uri "$releaseUrl/launcher-update.json"
$payload = [Convert]::FromBase64String($envelope.payload)
$rsa = [Security.Cryptography.RSA]::Create()
try {
    $rsa.FromXmlString([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'launcher-update-public.xml')))
    if (!$rsa.VerifyData($payload, [Convert]::FromBase64String($envelope.signature),
            [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)) {
        throw 'Invalid launcher manifest signature.'
    }
} finally { $rsa.Dispose() }

$manifest = [Text.Encoding]::UTF8.GetString($payload) | ConvertFrom-Json
$archiveName = "RISEN-Launcher-$version.zip"
if ($manifest.version -cne $version -or $manifest.archive.name -cne $archiveName -or
    $manifest.archive.url -cne "$releaseUrl/$archiveName" -or $manifest.executableSize -le 0) {
    throw 'Manifest does not describe the selected launcher.'
}
$archive = [IO.Path]::GetTempFileName()
try {
    Invoke-WebRequest -Uri "$releaseUrl/$archiveName" -OutFile $archive
    if ((Get-Item -LiteralPath $archive).Length -ne $manifest.archive.size -or
        (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $manifest.archive.sha256) {
        throw 'Downloaded archive does not match the signed manifest.'
    }
    $zip = [IO.Compression.ZipFile]::OpenRead($archive)
    try {
        $entry = $zip.GetEntry('RisenLauncher.exe')
        if ($zip.Entries.Count -ne 1 -or $null -eq $entry -or $entry.Length -ne $manifest.executableSize) {
            throw 'Unexpected launcher ZIP contents.'
        }
        $output = [IO.Directory]::CreateDirectory($OutputDirectory).FullName
        $exe = Join-Path $output 'RisenLauncher.exe'
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $exe, $true)
    } finally { $zip.Dispose() }
} finally { [IO.File]::Delete($archive) }

if ([Reflection.AssemblyName]::GetAssemblyName($exe).Version -ne [version]"$version.0") {
    throw 'Unexpected player executable version.'
}
$info = [ordered]@{ version = $version; size = (Get-Item -LiteralPath $exe).Length; sha256 = (Get-FileHash -LiteralPath $exe).Hash.ToLowerInvariant() }
[IO.File]::WriteAllText((Join-Path $output 'latest.json'), ($info | ConvertTo-Json -Compress))
Write-Output "Verified RISEN Launcher $version ($($info.sha256))"
