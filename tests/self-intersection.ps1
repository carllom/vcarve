param(
    [Parameter(Mandatory = $true)]
    [string] $Assembly
)

$ErrorActionPreference = 'Stop'
$directory = Join-Path ([System.IO.Path]::GetTempPath()) "vcarve-self-intersection-$([guid]::NewGuid())"
New-Item -ItemType Directory -Path $directory | Out-Null

try {
    $cases = @(
        @{
            Name = 'quadratic'
            Path = 'M 0 0 Q -0.5334 -0.0254 0.8128 -0.0254 L 100 100 L -100 100 Z'
            Circle = 0
        },
        @{
            Name = 'cubic'
            Path = 'M 0 0 C -0.3556 -0.0169333333333333 -0.0846666666666667 -0.0254 0.8128 -0.0254 L 100 100 L -100 100 Z'
            Circle = 0
        },
        @{
            Name = 'tangent-quadratic'
            Path = 'M 0 0 Q 2 -1 4 0 L 4 10 L 0 10 Z'
            Circle = 5
        },
        @{
            Name = 'tangent-cubic'
            Path = 'M 0 0 C 1.3333333333333333 -0.6666666666666667 2.6666666666666667 -0.6666666666666667 4 0 L 4 10 L 0 10 Z'
            Circle = 5
        }
    )

    $failures = 0
    foreach ($case in $cases) {
        $inputPath = Join-Path $directory "$($case.Name).svg"
        [System.IO.File]::WriteAllText($inputPath, "<svg xmlns=`"http://www.w3.org/2000/svg`">`n<path d=`"$($case.Path)`" />`n</svg>`n")
        dotnet $Assembly $inputPath | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "vcarve failed for $($case.Name)" }

        [xml] $svg = Get-Content (Join-Path $directory "$($case.Name)-annotated.svg") -Raw
        $circle = $svg.SelectNodes("//*[local-name()='circle']")[$case.Circle]
        $x = [double]::Parse($circle.cx, [System.Globalization.CultureInfo]::InvariantCulture)
        $y = [double]::Parse($circle.cy, [System.Globalization.CultureInfo]::InvariantCulture)
        $radius = [double]::Parse($circle.r, [System.Globalization.CultureInfo]::InvariantCulture)

        if ($case.Name -like 'tangent-*') {
            $failed = [math]::Abs($radius - 2) -gt 0.000001
            $detail = "radius=$radius, expected 2"
        }
        else {
            # The two Beziers are equivalent. Check each traced circle against the whole curve.
            $penetration = 0.0
            $circles = $svg.SelectNodes("//*[local-name()='circle']")
            foreach ($circleIndex in 0..10) {
                $circle = $circles[$circleIndex]
                $x = [double]::Parse($circle.cx, [System.Globalization.CultureInfo]::InvariantCulture)
                $y = [double]::Parse($circle.cy, [System.Globalization.CultureInfo]::InvariantCulture)
                $radius = [double]::Parse($circle.r, [System.Globalization.CultureInfo]::InvariantCulture)
                foreach ($i in 0..1000) {
                    $t = $i / 1000.0
                    $curveX = -1.0668 * $t * (1 - $t) + 0.8128 * $t * $t
                    $curveY = -0.0508 * $t * (1 - $t) - 0.0254 * $t * $t
                    $distance = [math]::Sqrt([math]::Pow($x - $curveX, 2) + [math]::Pow($y - $curveY, 2))
                    $penetration = [math]::Max($penetration, $radius - $distance)
                }
            }
            $failed = $penetration -gt 0.010001
            $detail = "maximum penetration=$penetration, allowed 0.01"
        }

        if ($failed) {
            Write-Output "FAIL $($case.Name): $detail"
            $failures++
        }
        else {
            Write-Output "PASS $($case.Name): $detail"
        }
    }

    if ($failures -ne 0) { exit 1 }
}
finally {
    Remove-Item -LiteralPath $directory -Recurse -Force
}
