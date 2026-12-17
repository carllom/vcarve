param(
    [Parameter(Mandatory = $true)]
    [string] $Assembly
)

$ErrorActionPreference = 'Stop'
$directory = Join-Path ([System.IO.Path]::GetTempPath()) "vcarve-outside-placement-$([guid]::NewGuid())"
New-Item -ItemType Directory -Path $directory | Out-Null

try {
    $inputPath = Join-Path $directory 'cusp.svg'
    $svg = @'
<svg xmlns="http://www.w3.org/2000/svg">
<path d="M 0 0 Q 0 0.0254 0.5588 -0.508 L 0.5588 3 Q 0 0.1778 0 0 Z" />
</svg>
'@
    [System.IO.File]::WriteAllText($inputPath, $svg)
    dotnet $Assembly $inputPath | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'vcarve failed for cusp' }

    [xml] $result = Get-Content (Join-Path $directory 'cusp-annotated.svg') -Raw
    $circles = $result.SelectNodes("//*[local-name()='circle']")
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    foreach ($circle in $circles) {
        $x = [double]::Parse($circle.cx, $culture)
        $radius = [double]::Parse($circle.r, $culture)
        if ($radius -gt 0 -and $x -lt -0.000001) {
            Write-Output "FAIL cusp: circle center x=$x is outside x >= 0"
            exit 1
        }
    }

    Write-Output 'PASS cusp: no nonzero circle center is outside x >= 0'

    foreach ($fill in @('nonzero', 'evenodd')) {
        $inner = if ($fill -eq 'nonzero') {
            'M 4 4 L 4 6 L 6 6 L 6 4 Z'
        }
        else {
            'M 4 4 L 6 4 L 6 6 L 4 6 Z'
        }
        $inputPath = Join-Path $directory "$fill.svg"
        $svg = "<svg xmlns=`"http://www.w3.org/2000/svg`">`n<g style=`"fill-rule:$fill`">`n<path d=`"M 0 0 L 10 0 L 10 10 L 0 10 Z $inner`" />`n</g>`n</svg>`n"
        [System.IO.File]::WriteAllText($inputPath, $svg)
        dotnet $Assembly $inputPath | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "vcarve failed for $fill" }

        function Assert-CircleInRegion([double] $x, [double] $y, [double] $radius) {
            if ($radius -le 0) { return }
            $dx = [Math]::Max([Math]::Max(4 - $x, $x - 6), 0)
            $dy = [Math]::Max([Math]::Max(4 - $y, $y - 6), 0)
            $holeDistance = [Math]::Sqrt($dx * $dx + $dy * $dy)
            $outerDistance = [Math]::Min([Math]::Min($x, 10 - $x), [Math]::Min($y, 10 - $y))
            if ($holeDistance -lt $radius - 0.0003 -or $outerDistance -lt $radius - 0.0003) {
                throw "$fill circle intersects the boundary: x=$x y=$y radius=$radius"
            }
        }

        [xml] $result = Get-Content (Join-Path $directory "$fill-annotated.svg") -Raw
        $circles = $result.SelectNodes("//*[local-name()='circle']")
        foreach ($circle in $circles) {
            Assert-CircleInRegion ([double]::Parse($circle.cx, $culture)) ([double]::Parse($circle.cy, $culture)) ([double]::Parse($circle.r, $culture))
        }

        $previous = $null
        $circleIndex = 0
        foreach ($line in Get-Content (Join-Path $directory "$fill.gcode")) {
            if ($line -match '^G00 Z') {
                $previous = $null
            }
            elseif ($line -match '^G01 X([-\d.]+) Y([-\d.]+) Z([-\d.]+)') {
                $current = @{
                    X = [double]::Parse($Matches[1], $culture)
                    Y = -[double]::Parse($Matches[2], $culture)
                    Radius = -[double]::Parse($Matches[3], $culture)
                }
                $circle = $circles[$circleIndex++]
                if ([Math]::Abs($current.X - [double]::Parse($circle.cx, $culture)) -gt 1e-8 -or
                    [Math]::Abs($current.Y - [double]::Parse($circle.cy, $culture)) -gt 1e-8 -or
                    [Math]::Abs($current.Radius - [double]::Parse($circle.r, $culture)) -gt 1e-8) {
                    throw "$fill annotation differs from the generated G-code."
                }
                Assert-CircleInRegion $current.X $current.Y $current.Radius
                if ($null -ne $previous) {
                    foreach ($i in 1..19) {
                        $t = $i / 20.0
                        Assert-CircleInRegion ($previous.X + $t * ($current.X - $previous.X)) `
                            ($previous.Y + $t * ($current.Y - $previous.Y)) `
                            ($previous.Radius + $t * ($current.Radius - $previous.Radius))
                    }
                }
                $previous = $current
            }
        }
        if ($circleIndex -ne $circles.Count) { throw "$fill annotation has $($circles.Count) circles but G-code has $circleIndex placements." }
        Write-Output "PASS $fill`: circles and cutting moves stay inside the region"
    }

    $inputPath = Join-Path $directory 'nonzero-overlap.svg'
    $svg = "<svg xmlns=`"http://www.w3.org/2000/svg`">`n<path d=`"M 0 0 L 10 0 L 10 10 L 0 10 Z M 4 4 L 6 4 L 6 6 L 4 6 Z`" />`n</svg>`n"
    [System.IO.File]::WriteAllText($inputPath, $svg)
    dotnet $Assembly $inputPath | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'vcarve failed for nonzero overlap' }
    [xml] $result = Get-Content (Join-Path $directory 'nonzero-overlap-annotated.svg') -Raw
    $insideOverlap = @($result.SelectNodes("//*[local-name()='circle']") | Where-Object {
        $x = [double]::Parse($_.cx, $culture)
        $y = [double]::Parse($_.cy, $culture)
        $radius = [double]::Parse($_.r, $culture)
        $x -gt 4 -and $x -lt 6 -and $y -gt 4 -and $y -lt 6 -and $radius -gt 0
    })
    if ($insideOverlap.Count -eq 0) { throw 'Same-direction nonzero overlap was incorrectly treated as a hole.' }
    Write-Output 'PASS nonzero: same-direction overlap remains filled'
}
finally {
    Remove-Item -LiteralPath $directory -Recurse -Force
}
