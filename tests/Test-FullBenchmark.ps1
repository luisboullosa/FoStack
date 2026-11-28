param(
    [string]$Model = "minicpm-v:latest",
    [string]$EvalBaseUrl = "http://127.0.0.1:8082/v1",
    [int]$Runs = 3,
    [int]$EvalRuns = 1,
    [int]$MaxDimension = 1000,
    [switch]$NoAlign
)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false

$root = Split-Path $PSScriptRoot -Parent
$outputRoot = Join-Path $root "tests\output\full-benchmark"
$runner = Join-Path $root "tests\runner"
$imagesRoot = Join-Path $root "tests\images"
$alignBeforeStack = -not $NoAlign.IsPresent

function Convert-MetadataValueToDouble {
    param($Value)

    if ($null -eq $Value) {
        return $null
    }

    if ($Value -is [double] -or $Value -is [single] -or $Value -is [decimal]) {
        return [double]$Value
    }

    if ($Value -is [int] -or $Value -is [long] -or $Value -is [short] -or $Value -is [byte]) {
        return [double]$Value
    }

    $parsed = 0.0
    $text = [string]$Value
    if ([double]::TryParse($text, [ref]$parsed)) {
        return $parsed
    }

    if ($text -match '^(?<numerator>-?\d+(?:\.\d+)?)\s*/\s*(?<denominator>\d+(?:\.\d+)?)$') {
        $denominator = [double]$Matches['denominator']
        if ([Math]::Abs($denominator) -gt 0.000001) {
            return ([double]$Matches['numerator']) / $denominator
        }
    }

    return $null
}

function Get-MetadataQueryValue {
    param(
        $Metadata,
        [string[]]$Queries
    )

    if ($null -eq $Metadata) {
        return $null
    }

    foreach ($query in $Queries) {
        try {
            $value = $Metadata.GetQuery($query)
            if ($null -ne $value) {
                return $value
            }
        } catch {
        }
    }

    return $null
}

function Get-SequenceIndexFromName {
    param([string]$FileName)

    $match = [regex]::Match([System.IO.Path]::GetFileNameWithoutExtension($FileName), '(\d+)(?!.*\d)')
    if ($match.Success) {
        return [int]$match.Groups[1].Value
    }

    return $null
}

function Format-NullableNumber {
    param($Value, [string]$Format = 'F2')

    if ($null -eq $Value) {
        return 'n/a'
    }

    return ([double]$Value).ToString($Format, [System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-SetFocusMetadata {
    param($Set)

    Add-Type -AssemblyName PresentationCore
    $rows = @()
    $files = Get-TestImages $Set.FullName | Sort-Object Name
    $ordinal = 0
    foreach ($file in $files) {
        $ordinal++
        $stream = [System.IO.File]::OpenRead($file.FullName)
        try {
            $decoder = [System.Windows.Media.Imaging.BitmapDecoder]::Create(
                $stream,
                [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
                [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
            $metadata = $decoder.Frames[0].Metadata

            $focusDistanceRaw = Get-MetadataQueryValue -Metadata $metadata -Queries @(
                '/app1/ifd/exif/{ushort=37382}',
                '/ifd/exif/{ushort=37382}',
                '/app1/ifd/exif/{ushort=41988}',
                '/ifd/exif/{ushort=41988}',
                'System.Photo.SubjectDistance'
            )
            $focalLengthRaw = Get-MetadataQueryValue -Metadata $metadata -Queries @(
                'System.Photo.FocalLength',
                '/app1/ifd/exif/{ushort=37386}',
                '/ifd/exif/{ushort=37386}'
            )

            $rows += [pscustomobject]@{
                SetName = $Set.Name
                FileName = $file.Name
                SequenceOrdinal = $ordinal
                SequenceIndexFromName = Get-SequenceIndexFromName -FileName $file.Name
                FocusDistance = Convert-MetadataValueToDouble $focusDistanceRaw
                FocusDistanceRaw = if ($null -ne $focusDistanceRaw) { [string]$focusDistanceRaw } else { $null }
                FocalLengthMm = Convert-MetadataValueToDouble $focalLengthRaw
                FocalLengthRaw = if ($null -ne $focalLengthRaw) { [string]$focalLengthRaw } else { $null }
            }
        } finally {
            $stream.Dispose()
        }
    }

    $focusRows = @($rows | Where-Object { $null -ne $_.FocusDistance })
    $focalRows = @($rows | Where-Object { $null -ne $_.FocalLengthMm })
    $sequenceRows = @($rows | Where-Object { $null -ne $_.SequenceIndexFromName })

    return [pscustomobject]@{
        Rows = $rows
        Summary = [pscustomobject]@{
            FocusDistanceAvailable = $focusRows.Count -gt 0
            FocusDistanceCount = $focusRows.Count
            FocusDistanceMin = if ($focusRows.Count -gt 0) { [math]::Round((($focusRows | Measure-Object FocusDistance -Minimum).Minimum), 4) } else { $null }
            FocusDistanceMax = if ($focusRows.Count -gt 0) { [math]::Round((($focusRows | Measure-Object FocusDistance -Maximum).Maximum), 4) } else { $null }
            FocalLengthAvailable = $focalRows.Count -gt 0
            FocalLengthMin = if ($focalRows.Count -gt 0) { [math]::Round((($focalRows | Measure-Object FocalLengthMm -Minimum).Minimum), 4) } else { $null }
            FocalLengthMax = if ($focalRows.Count -gt 0) { [math]::Round((($focalRows | Measure-Object FocalLengthMm -Maximum).Maximum), 4) } else { $null }
            SequenceIndexMin = if ($sequenceRows.Count -gt 0) { (($sequenceRows | Measure-Object SequenceIndexFromName -Minimum).Minimum) } else { $null }
            SequenceIndexMax = if ($sequenceRows.Count -gt 0) { (($sequenceRows | Measure-Object SequenceIndexFromName -Maximum).Maximum) } else { $null }
        }
    }
}

function Get-PreviewBitmapSource {
    param([string]$ImagePath, [int]$MaxPreviewDimension = 384)

    Add-Type -AssemblyName PresentationCore
    Add-Type -AssemblyName WindowsBase

    $stream = [System.IO.File]::OpenRead($ImagePath)
    try {
        $decoder = [System.Windows.Media.Imaging.BitmapDecoder]::Create(
            $stream,
            [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
            [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        $source = $decoder.Frames[0]

        if ([Math]::Max($source.PixelWidth, $source.PixelHeight) -gt $MaxPreviewDimension) {
            $scale = $MaxPreviewDimension / [Math]::Max($source.PixelWidth, $source.PixelHeight)
            $source = New-Object System.Windows.Media.Imaging.TransformedBitmap(
                $source,
                (New-Object System.Windows.Media.ScaleTransform($scale, $scale)))
        }

        if ($source.CanFreeze) {
            $source.Freeze()
        }

        return $source
    } finally {
        $stream.Dispose()
    }
}

function Get-DeterministicImageMetrics {
    param([string]$ImagePath)

    $source = Get-PreviewBitmapSource -ImagePath $ImagePath
    $gray = New-Object System.Windows.Media.Imaging.FormatConvertedBitmap
    $gray.BeginInit()
    $gray.Source = $source
    $gray.DestinationFormat = [System.Windows.Media.PixelFormats]::Gray8
    $gray.EndInit()
    if ($gray.CanFreeze) {
        $gray.Freeze()
    }

    $width = $gray.PixelWidth
    $height = $gray.PixelHeight
    $stride = $width
    $pixels = New-Object byte[] ($stride * $height)
    $gray.CopyPixels($pixels, $stride, 0)

    $detailSum = 0.0
    $detailSquaredSum = 0.0
    $localContrastSum = 0.0
    $haloRatioSum = 0.0
    $haloSampleCount = 0
    $edgeDoubleImageEnergySum = 0.0
    $edgeDoubleImageSampleCount = 0
    $phaseDisagreementSum = 0.0
    $phaseSampleCount = 0
    $tileSize = [Math]::Max(8, [Math]::Floor([Math]::Min($width, $height) / 12))
    $tilesX = [Math]::Max(1, [Math]::Floor($width / $tileSize))
    $tilesY = [Math]::Max(1, [Math]::Floor($height / $tileSize))
    $tileDetailSums = @()
    $sampleCount = 0

    for ($y = 1; $y -lt ($height - 1); $y++) {
        $row = $y * $stride
        $rowPrev = ($y - 1) * $stride
        $rowNext = ($y + 1) * $stride
        for ($x = 1; $x -lt ($width - 1); $x++) {
            $index = $row + $x
            $center = [double]$pixels[$index]
            $left = [double]$pixels[$index - 1]
            $right = [double]$pixels[$index + 1]
            $up = [double]$pixels[$rowPrev + $x]
            $down = [double]$pixels[$rowNext + $x]

            $laplacian = [Math]::Abs((4.0 * $center) - $left - $right - $up - $down)
            $detailSum += $laplacian
            $detailSquaredSum += $laplacian * $laplacian

            $neighborMean = ($left + $right + $up + $down) / 4.0
            $localContrastSum += [Math]::Abs($center - $neighborMean)

            $edgeStrength = [Math]::Abs($right - $left) + [Math]::Abs($down - $up)
            if ($edgeStrength -ge 24.0) {
                $haloRatioSum += $laplacian / ($edgeStrength + 1.0)
                $haloSampleCount++

                if ($x -ge 2 -and $x -lt ($width - 2) -and $y -ge 2 -and $y -lt ($height - 2)) {
                    $gx = $right - $left
                    $gy = $down - $up

                    if ([Math]::Abs($gx) -ge [Math]::Abs($gy)) {
                        $prev2 = [double]$pixels[$index - 2]
                        $next2 = [double]$pixels[$index + 2]
                        $mainTransition = [Math]::Abs($gx)
                        $sideLobeEnergy = [Math]::Abs($left - $prev2) + [Math]::Abs($next2 - $right)
                    } else {
                        $prev2 = [double]$pixels[$rowPrev - $stride + $x]
                        $next2 = [double]$pixels[$rowNext + $stride + $x]
                        $mainTransition = [Math]::Abs($gy)
                        $sideLobeEnergy = [Math]::Abs($up - $prev2) + [Math]::Abs($next2 - $down)
                    }

                    $edgeDoubleImageEnergySum += $sideLobeEnergy / ($mainTransition + 1.0)
                    $edgeDoubleImageSampleCount++

                    $sumCos = 0.0
                    $sumSin = 0.0
                    $neighborWeight = 0.0
                    for ($neighborY = $y - 1; $neighborY -le ($y + 1); $neighborY++) {
                        $neighborRow = $neighborY * $stride
                        $neighborRowPrev = ($neighborY - 1) * $stride
                        $neighborRowNext = ($neighborY + 1) * $stride
                        for ($neighborX = $x - 1; $neighborX -le ($x + 1); $neighborX++) {
                            $neighborIndex = $neighborRow + $neighborX
                            $neighborLeft = [double]$pixels[$neighborIndex - 1]
                            $neighborRight = [double]$pixels[$neighborIndex + 1]
                            $neighborUp = [double]$pixels[$neighborRowPrev + $neighborX]
                            $neighborDown = [double]$pixels[$neighborRowNext + $neighborX]
                            $neighborGx = $neighborRight - $neighborLeft
                            $neighborGy = $neighborDown - $neighborUp
                            $neighborMagnitude = [Math]::Sqrt(($neighborGx * $neighborGx) + ($neighborGy * $neighborGy))
                            if ($neighborMagnitude -ge 12.0) {
                                $phaseAngle2 = 2.0 * [Math]::Atan2($neighborGy, $neighborGx)
                                $sumCos += [Math]::Cos($phaseAngle2) * $neighborMagnitude
                                $sumSin += [Math]::Sin($phaseAngle2) * $neighborMagnitude
                                $neighborWeight += $neighborMagnitude
                            }
                        }
                    }

                    if ($neighborWeight -gt 0.0) {
                        $coherence = [Math]::Sqrt(($sumCos * $sumCos) + ($sumSin * $sumSin)) / $neighborWeight
                        $phaseDisagreementSum += (1.0 - [Math]::Max(0.0, [Math]::Min(1.0, $coherence)))
                        $phaseSampleCount++
                    }
                }
            }

            $sampleCount++
        }
    }

    if ($sampleCount -le 0) {
        return [pscustomobject]@{
            Width = $width
            Height = $height
            DetailLaplacianMean = 0.0
            DetailLaplacianStdDev = 0.0
            LocalContrastMean = 0.0
            HaloPenalty = 0.0
            SeamPatchinessPenalty = 0.0
            EdgeDoubleImageEnergy = 0.0
            LocalPhaseDisagreement = 0.0
        }
    }

    for ($tileY = 0; $tileY -lt $tilesY; $tileY++) {
        for ($tileX = 0; $tileX -lt $tilesX; $tileX++) {
            $startX = $tileX * $tileSize
            $startY = $tileY * $tileSize
            $endX = [Math]::Min($width - 2, $startX + $tileSize - 1)
            $endY = [Math]::Min($height - 2, $startY + $tileSize - 1)
            $tileSampleCount = 0
            $tileDetailSum = 0.0

            for ($y = [Math]::Max(1, $startY); $y -le $endY; $y++) {
                $row = $y * $stride
                $rowPrev = ($y - 1) * $stride
                $rowNext = ($y + 1) * $stride
                for ($x = [Math]::Max(1, $startX); $x -le $endX; $x++) {
                    $index = $row + $x
                    $center = [double]$pixels[$index]
                    $left = [double]$pixels[$index - 1]
                    $right = [double]$pixels[$index + 1]
                    $up = [double]$pixels[$rowPrev + $x]
                    $down = [double]$pixels[$rowNext + $x]

                    $tileDetailSum += [Math]::Abs((4.0 * $center) - $left - $right - $up - $down)
                    $tileSampleCount++
                }
            }

            if ($tileSampleCount -gt 0) {
                $tileDetailSums += ($tileDetailSum / $tileSampleCount)
            }
        }
    }

    $detailMean = $detailSum / $sampleCount
    $detailVariance = [Math]::Max(0.0, ($detailSquaredSum / $sampleCount) - ($detailMean * $detailMean))
    $haloPenalty = if ($haloSampleCount -gt 0) { $haloRatioSum / $haloSampleCount } else { 0.0 }
    $seamPenalty = 0.0
    if ($tileDetailSums.Count -gt 1) {
        $tileMean = ($tileDetailSums | Measure-Object -Average).Average
        $tileVariance = 0.0
        foreach ($tileMeanValue in $tileDetailSums) {
            $delta = [double]$tileMeanValue - [double]$tileMean
            $tileVariance += $delta * $delta
        }

        $tileVariance /= $tileDetailSums.Count
        $tileStdDev = [Math]::Sqrt($tileVariance)
        $seamPenalty = $tileStdDev / ([Math]::Max(1.0, $detailMean))
    }

    $edgeDoubleImageEnergy = if ($edgeDoubleImageSampleCount -gt 0) { $edgeDoubleImageEnergySum / $edgeDoubleImageSampleCount } else { 0.0 }
    $localPhaseDisagreement = if ($phaseSampleCount -gt 0) { $phaseDisagreementSum / $phaseSampleCount } else { 0.0 }

    return [pscustomobject]@{
        Width = $width
        Height = $height
        DetailLaplacianMean = [math]::Round($detailMean, 4)
        DetailLaplacianStdDev = [math]::Round([Math]::Sqrt($detailVariance), 4)
        LocalContrastMean = [math]::Round(($localContrastSum / $sampleCount), 4)
        HaloPenalty = [math]::Round($haloPenalty, 6)
        SeamPatchinessPenalty = [math]::Round($seamPenalty, 6)
        EdgeDoubleImageEnergy = [math]::Round($edgeDoubleImageEnergy, 6)
        LocalPhaseDisagreement = [math]::Round($localPhaseDisagreement, 6)
    }
}

function Get-NormalizedMetricValue {
    param(
        [double]$Value,
        [double]$Minimum,
        [double]$Maximum,
        [bool]$HigherIsBetter = $true
    )

    if ([Math]::Abs($Maximum - $Minimum) -lt 0.000001) {
        return 50.0
    }

    $normalized = (($Value - $Minimum) / ($Maximum - $Minimum)) * 100.0
    if (-not $HigherIsBetter) {
        $normalized = 100.0 - $normalized
    }

    return [Math]::Max(0.0, [Math]::Min(100.0, $normalized))
}

function Add-BackendDeterministicScores {
    param($Rows)

    foreach ($group in ($Rows | Group-Object Set)) {
        $setRows = @($group.Group)
        $detailValues = $setRows | ForEach-Object { [double]$_.DeterministicMetrics.DetailLaplacianMean }
        $contrastValues = $setRows | ForEach-Object { [double]$_.DeterministicMetrics.LocalContrastMean }
        $haloValues = $setRows | ForEach-Object { [double]$_.DeterministicMetrics.HaloPenalty }
        $seamValues = $setRows | ForEach-Object { [double]$_.DeterministicMetrics.SeamPatchinessPenalty }
        $edgeDoubleValues = $setRows | ForEach-Object { [double]$_.DeterministicMetrics.EdgeDoubleImageEnergy }
        $phaseValues = $setRows | ForEach-Object { [double]$_.DeterministicMetrics.LocalPhaseDisagreement }

        $detailMin = ($detailValues | Measure-Object -Minimum).Minimum
        $detailMax = ($detailValues | Measure-Object -Maximum).Maximum
        $contrastMin = ($contrastValues | Measure-Object -Minimum).Minimum
        $contrastMax = ($contrastValues | Measure-Object -Maximum).Maximum
        $haloMin = ($haloValues | Measure-Object -Minimum).Minimum
        $haloMax = ($haloValues | Measure-Object -Maximum).Maximum
        $seamMin = ($seamValues | Measure-Object -Minimum).Minimum
        $seamMax = ($seamValues | Measure-Object -Maximum).Maximum
        $edgeDoubleMin = ($edgeDoubleValues | Measure-Object -Minimum).Minimum
        $edgeDoubleMax = ($edgeDoubleValues | Measure-Object -Maximum).Maximum
        $phaseMin = ($phaseValues | Measure-Object -Minimum).Minimum
        $phaseMax = ($phaseValues | Measure-Object -Maximum).Maximum

        foreach ($row in $setRows) {
            $detailScore = Get-NormalizedMetricValue -Value $row.DeterministicMetrics.DetailLaplacianMean -Minimum $detailMin -Maximum $detailMax -HigherIsBetter $true
            $contrastScore = Get-NormalizedMetricValue -Value $row.DeterministicMetrics.LocalContrastMean -Minimum $contrastMin -Maximum $contrastMax -HigherIsBetter $true
            $haloScore = Get-NormalizedMetricValue -Value $row.DeterministicMetrics.HaloPenalty -Minimum $haloMin -Maximum $haloMax -HigherIsBetter $false
            $seamScore = Get-NormalizedMetricValue -Value $row.DeterministicMetrics.SeamPatchinessPenalty -Minimum $seamMin -Maximum $seamMax -HigherIsBetter $false
            $edgeDoubleScore = Get-NormalizedMetricValue -Value $row.DeterministicMetrics.EdgeDoubleImageEnergy -Minimum $edgeDoubleMin -Maximum $edgeDoubleMax -HigherIsBetter $false
            $phaseScore = Get-NormalizedMetricValue -Value $row.DeterministicMetrics.LocalPhaseDisagreement -Minimum $phaseMin -Maximum $phaseMax -HigherIsBetter $false
            $deterministicQualityScore = [math]::Round((0.25 * $detailScore) + (0.15 * $contrastScore) + (0.15 * $haloScore) + (0.15 * $seamScore) + (0.15 * $edgeDoubleScore) + (0.15 * $phaseScore), 1)

            Add-Member -InputObject $row -NotePropertyName DetailRankScore -NotePropertyValue ([math]::Round($detailScore, 1)) -Force
            Add-Member -InputObject $row -NotePropertyName ContrastRankScore -NotePropertyValue ([math]::Round($contrastScore, 1)) -Force
            Add-Member -InputObject $row -NotePropertyName HaloRankScore -NotePropertyValue ([math]::Round($haloScore, 1)) -Force
            Add-Member -InputObject $row -NotePropertyName SeamRankScore -NotePropertyValue ([math]::Round($seamScore, 1)) -Force
            Add-Member -InputObject $row -NotePropertyName EdgeDoubleRankScore -NotePropertyValue ([math]::Round($edgeDoubleScore, 1)) -Force
            Add-Member -InputObject $row -NotePropertyName PhaseRankScore -NotePropertyValue ([math]::Round($phaseScore, 1)) -Force
            Add-Member -InputObject $row -NotePropertyName DeterministicQualityScore -NotePropertyValue $deterministicQualityScore -Force
        }
    }

    return $Rows
}

function Get-HeatCell {
    param($Value)

    if ($null -eq $Value) {
        return ' n/a'
    }

    $numericValue = [double]$Value
    $glyph = if ($numericValue -lt 20) { '.' } elseif ($numericValue -lt 40) { ':' } elseif ($numericValue -lt 60) { '*' } elseif ($numericValue -lt 80) { '#' } else { '@' }
    return '{0} {1}' -f $glyph, ([math]::Round($numericValue, 1).ToString('0.0', [System.Globalization.CultureInfo]::InvariantCulture))
}

function Write-BackendQualityArtifacts {
    param(
        [object[]]$Rows,
        [object[]]$Comparisons,
        [object[]]$FocusMetadataRows
    )

    $matrixCsvPath = Join-Path $outputRoot 'backend-quality-matrix.csv'
    $focusCsvPath = Join-Path $outputRoot 'backend-quality-focus-metadata.csv'
    $matrixMdPath = Join-Path $outputRoot 'backend-quality-matrix.md'
    $heatmapMdPath = Join-Path $outputRoot 'backend-quality-heatmap.md'

    $Rows | Export-Csv -Path $matrixCsvPath -NoTypeInformation -Encoding UTF8
    $FocusMetadataRows | Export-Csv -Path $focusCsvPath -NoTypeInformation -Encoding UTF8

    $matrixLines = New-Object System.Collections.Generic.List[string]
    $matrixLines.Add('# Backend Quality Matrix')
    $matrixLines.Add('')
    $matrixLines.Add('| Set | Backend | LLM Wall | Artifact | Deterministic | Detail | Contrast | Halo | Seam | Double Edge | Phase | Focus Distance | Focal Length | Pairwise |')
    $matrixLines.Add('| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- | --- |')
    foreach ($row in ($Rows | Sort-Object Set, Backend)) {
        $pairwise = ($Comparisons | Where-Object { $_.Set -eq $row.Set } | Select-Object -First 1).ComparisonSnippet
        $matrixLines.Add(
            ('| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} | {8} | {9} | {10} | {11} | {12} | {13} |' -f
                $row.Set,
                $row.Backend,
                (Format-NullableNumber $row.EvalWallMs 'F1'),
                (Format-NullableNumber $row.ArtifactScore 'F1'),
                (Format-NullableNumber $row.DeterministicQualityScore 'F1'),
                (Format-NullableNumber $row.DeterministicMetrics.DetailLaplacianMean 'F4'),
                (Format-NullableNumber $row.DeterministicMetrics.LocalContrastMean 'F4'),
                (Format-NullableNumber $row.DeterministicMetrics.HaloPenalty 'F6'),
                (Format-NullableNumber $row.DeterministicMetrics.SeamPatchinessPenalty 'F6'),
                (Format-NullableNumber $row.DeterministicMetrics.EdgeDoubleImageEnergy 'F6'),
                (Format-NullableNumber $row.DeterministicMetrics.LocalPhaseDisagreement 'F6'),
                $row.FocusDistanceSummary,
                $row.FocalLengthSummary,
                $(if ($pairwise) { $pairwise } else { '' }))
        )
    }
    $matrixLines | Set-Content -Path $matrixMdPath -Encoding UTF8

    $heatmapLines = New-Object System.Collections.Generic.List[string]
    $heatmapLines.Add('# Backend Quality Heatmap')
    $heatmapLines.Add('')
    $heatmapLines.Add('Legend: . very low, : low, * medium, # high, @ very high.')
    $heatmapLines.Add('')
    foreach ($group in ($Rows | Group-Object Set)) {
        $heatmapLines.Add('## ' + $group.Name)
        $heatmapLines.Add('')
        $referenceRow = $group.Group | Select-Object -First 1
        $heatmapLines.Add(('Focus distance: {0} | Focal length: {1}' -f $referenceRow.FocusDistanceSummary, $referenceRow.FocalLengthSummary))
        $heatmapLines.Add('')
        $heatmapLines.Add('| Backend | Artifact | Deterministic | Detail | Contrast | Halo | Seam | Double Edge | Phase | Eval Wall | Pairwise |')
        $heatmapLines.Add('| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |')
        foreach ($row in ($group.Group | Sort-Object Backend)) {
            $pairwise = ($Comparisons | Where-Object { $_.Set -eq $row.Set } | Select-Object -First 1).ComparisonSnippet
            $heatmapLines.Add(
                ('| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} | {8} | {9} | {10} |' -f
                    $row.Backend,
                    (Get-HeatCell $row.ArtifactScore),
                    (Get-HeatCell $row.DeterministicQualityScore),
                    (Get-HeatCell $row.DetailRankScore),
                    (Get-HeatCell $row.ContrastRankScore),
                    (Get-HeatCell $row.HaloRankScore),
                    (Get-HeatCell $row.SeamRankScore),
                    (Get-HeatCell $row.EdgeDoubleRankScore),
                    (Get-HeatCell $row.PhaseRankScore),
                    (Get-HeatCell $row.EvalWallMs),
                    $(if ($pairwise) { $pairwise } else { '' }))
            )
        }
        $heatmapLines.Add('')
    }
    $heatmapLines | Set-Content -Path $heatmapMdPath -Encoding UTF8

    return [pscustomobject]@{
        MatrixCsvPath = $matrixCsvPath
        FocusCsvPath = $focusCsvPath
        MatrixMarkdownPath = $matrixMdPath
        HeatmapMarkdownPath = $heatmapMdPath
    }
}

function Resolve-CuviBinPath {
    if ($env:CUVI_PATH -and (Test-Path $env:CUVI_PATH)) {
        return $env:CUVI_PATH
    }

    if ($env:CUVI_ROOT) {
        $candidate = Join-Path $env:CUVI_ROOT "bin"
        if (Test-Path $candidate) {
            return $candidate
        }
    }

    return $null
}

function Add-CuviRuntime([string]$destinationDir) {
    $cuviBin = Resolve-CuviBinPath
    if (-not $cuviBin) { Write-Error "CUVI runtime not found. Set CUVI_PATH or CUVI_ROOT."; return }
    $cuviDll = Join-Path $cuviBin "cuvi64_202.dll"
    if (-not (Test-Path $cuviDll)) { Write-Error "CUVI runtime DLL not found at $cuviDll."; return }
    $env:PATH = "$cuviBin;$env:PATH"
    Copy-Item $cuviDll -Destination $destinationDir -Force
}

function Get-TestImages($path) {
    Get-ChildItem $path -File | Where-Object { $_.Extension -in '.tif', '.tiff', '.dng', '.jpg', '.jpeg' }
}

function Get-ImageSets {
    if (-not (Test-Path $imagesRoot)) {
        return @()
    }

    $sets = @()
    foreach ($dir in (Get-ChildItem $imagesRoot -Directory)) {
        $count = (Get-TestImages $dir.FullName).Count
        if ($count -ge 2) {
            $sets += [pscustomobject]@{ Name = $dir.Name; FullName = $dir.FullName; ImageCount = $count }
        }
    }

    $rootCount = (Get-TestImages $imagesRoot).Count
    if ($rootCount -ge 2) {
        $sets = @([pscustomobject]@{ Name = "root"; FullName = $imagesRoot; ImageCount = $rootCount }) + $sets
    }

    return $sets
}

function Invoke-Runner {
    param(
        [string]$RunnerExePath,
        [string[]]$Arguments
    )

    try {
        $output = & $RunnerExePath @Arguments 2>&1 | ForEach-Object { "$_" }
        return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
    } catch {
        return [pscustomobject]@{ ExitCode = 1; Output = @("$_") }
    }
}

function Get-RunnerTelemetryObject {
    param([string[]]$Output)

    $telemetryLine = $Output | Where-Object { $_ -like 'TELEMETRY *' } | Select-Object -Last 1
    if ([string]::IsNullOrWhiteSpace($telemetryLine)) {
        return $null
    }

    $json = $telemetryLine.Substring(10)
    try {
        return $json | ConvertFrom-Json
    } catch {
        return $null
    }
}

function Get-AverageValueOrNull {
    param(
        [object[]]$Values,
        [int]$Digits = 1
    )

    $filtered = @($Values | Where-Object { $null -ne $_ })
    if ($filtered.Count -eq 0) {
        return $null
    }

    return [math]::Round((($filtered | Measure-Object -Average).Average), $Digits)
}

function Get-MaxValueOrNull {
    param(
        [object[]]$Values,
        [int]$Digits = 1
    )

    $filtered = @($Values | Where-Object { $null -ne $_ })
    if ($filtered.Count -eq 0) {
        return $null
    }

    return [math]::Round((($filtered | Measure-Object -Maximum).Maximum), $Digits)
}

function Get-RunnerTelemetrySummary {
    param([object[]]$TelemetryRuns)

    $availableRuns = @($TelemetryRuns | Where-Object { $_.available })
    if ($availableRuns.Count -eq 0) {
        return [pscustomobject]@{
            Available = $false
            ImageCount = $null
            PyramidLevels = $null
            ResizedImageCount = $null
            LoadImagesMs = $null
            ResizeImagesMs = $null
            PyramidBuildMs = $null
            FocusMeasureMs = $null
            FusionMs = $null
            NormalizeMs = $null
            ReconstructionMs = $null
            DownloadMs = $null
            ExportMs = $null
            TrackedGpuPeakBytes = $null
            TrackedGpuPeakMiB = $null
            TrackedGpuBytesAtExit = $null
            TrackedGpuBytesAtExitMiB = $null
        }
    }

    $peakBytes = Get-MaxValueOrNull -Values ($availableRuns | ForEach-Object { [double]$_.trackedGpuPeakBytes }) -Digits 0
    $exitBytes = Get-MaxValueOrNull -Values ($availableRuns | ForEach-Object { [double]$_.trackedGpuBytesAtExit }) -Digits 0

    return [pscustomobject]@{
        Available = $true
        ImageCount = [int]$availableRuns[0].imageCount
        PyramidLevels = [int]$availableRuns[0].pyramidLevels
        ResizedImageCount = [int](Get-MaxValueOrNull -Values ($availableRuns | ForEach-Object { [double]$_.resizedImageCount }) -Digits 0)
        LoadImagesMs = Get-AverageValueOrNull -Values ($availableRuns | ForEach-Object { [double]$_.loadImagesMs })
        ResizeImagesMs = Get-AverageValueOrNull -Values ($availableRuns | ForEach-Object { [double]$_.resizeImagesMs })
        PyramidBuildMs = Get-AverageValueOrNull -Values ($availableRuns | ForEach-Object { [double]$_.pyramidBuildMs })
        FocusMeasureMs = Get-AverageValueOrNull -Values ($availableRuns | ForEach-Object { [double]$_.focusMeasureMs })
        FusionMs = Get-AverageValueOrNull -Values ($availableRuns | ForEach-Object { [double]$_.fusionMs })
        NormalizeMs = Get-AverageValueOrNull -Values ($availableRuns | ForEach-Object { [double]$_.normalizeMs })
        ReconstructionMs = Get-AverageValueOrNull -Values ($availableRuns | ForEach-Object { [double]$_.reconstructionMs })
        DownloadMs = Get-AverageValueOrNull -Values ($availableRuns | ForEach-Object { [double]$_.downloadMs })
        ExportMs = Get-AverageValueOrNull -Values ($availableRuns | ForEach-Object { [double]$_.exportMs })
        TrackedGpuPeakBytes = $peakBytes
        TrackedGpuPeakMiB = if ($null -ne $peakBytes) { [math]::Round(($peakBytes / 1MB), 2) } else { $null }
        TrackedGpuBytesAtExit = $exitBytes
        TrackedGpuBytesAtExitMiB = if ($null -ne $exitBytes) { [math]::Round(($exitBytes / 1MB), 4) } else { $null }
    }
}

function Format-NativeTelemetrySummary {
    param($Telemetry)

    if ($null -eq $Telemetry -or -not $Telemetry.Available) {
        return $null
    }

    return ('load {0} | pyr {1} | focus {2} | fuse {3} | peak {4} MiB' -f
        (Format-NullableNumber $Telemetry.LoadImagesMs 'F1'),
        (Format-NullableNumber $Telemetry.PyramidBuildMs 'F1'),
        (Format-NullableNumber $Telemetry.FocusMeasureMs 'F1'),
        (Format-NullableNumber $Telemetry.FusionMs 'F1'),
        (Format-NullableNumber $Telemetry.TrackedGpuPeakMiB 'F2'))
}

function Get-RunnerArgs {
    param(
        [string[]]$BaseArguments,
        [bool]$IncludeAlign = $false
    )

    $commandArgs = $BaseArguments + @("--max-dimension", "$MaxDimension")
    if ($IncludeAlign) {
        $commandArgs += '--align'
    }

    return $commandArgs
}

function Get-OutputDimensions([string]$path) {
    Add-Type -AssemblyName PresentationCore
    $stream = [System.IO.File]::OpenRead($path)
    try {
        $decoder = [System.Windows.Media.Imaging.BitmapDecoder]::Create(
            $stream,
            [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
            [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        $frame = $decoder.Frames[0]
        return [pscustomobject]@{ Width = $frame.PixelWidth; Height = $frame.PixelHeight }
    } finally {
        $stream.Dispose()
    }
}

function New-RunnerStage {
    param([string]$Backend)

    $stageDir = Join-Path $outputRoot ("runner-{0}" -f $Backend.ToLower())
    New-Item -ItemType Directory -Path $stageDir -Force | Out-Null
    Copy-Item (Join-Path $runnerBin '*') -Destination $stageDir -Recurse -Force

    $dllSrc = Join-Path $root "artifacts\native-$($Backend.ToLower())\Release\FocusStacker.Native.dll"
    Copy-Item $dllSrc -Destination (Join-Path $stageDir 'FocusStacker.Native.dll') -Force

    if ($Backend -eq 'CUVI') {
        Add-CuviRuntime $stageDir
    }

    return Join-Path $stageDir 'TestRunner.exe'
}

function Get-NumLevels([int]$width, [int]$height) {
    $minDimension = [Math]::Min($width, $height)
    $levels = 0
    while ($minDimension -gt 32) {
        $minDimension = [Math]::Floor($minDimension / 2)
        $levels++
    }

    return [Math]::Max($levels, 1)
}

function Convert-ToJpeg {
    param([string]$TiffPath, [string]$JpegPath, [int]$ConversionMaxDimension = 1024)

    Add-Type -AssemblyName PresentationCore
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $stream = [System.IO.File]::OpenRead($TiffPath)
    try {
        $decoder = [System.Windows.Media.Imaging.BitmapDecoder]::Create(
            $stream,
            [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
            [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        $frame = $decoder.Frames[0]

        $source = $frame
        $w = $frame.PixelWidth
        $h = $frame.PixelHeight
        if ([Math]::Max($w, $h) -gt $ConversionMaxDimension) {
            $scale = $ConversionMaxDimension / [Math]::Max($w, $h)
            $source = New-Object System.Windows.Media.Imaging.TransformedBitmap(
                $frame,
                (New-Object System.Windows.Media.ScaleTransform($scale, $scale)))
        }

        $encoder = New-Object System.Windows.Media.Imaging.JpegBitmapEncoder
        $encoder.QualityLevel = 95
        $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($source))

        $outStream = [System.IO.File]::Create($JpegPath)
        try {
            $encoder.Save($outStream)
        } finally {
            $outStream.Dispose()
        }
    } finally {
        $stream.Dispose()
        $stopwatch.Stop()
    }

    return [math]::Round($stopwatch.Elapsed.TotalMilliseconds, 1)
}

function Invoke-OpenAiVisionEval {
    param(
        [string]$Prompt,
        [string[]]$ImagePaths
    )

    $content = @(
        @{
            type = 'text'
            text = $Prompt
        }
    )

    foreach ($imagePath in $ImagePaths) {
        $bytes = [System.IO.File]::ReadAllBytes($imagePath)
        $content += @{
            type = 'image_url'
            image_url = @{
                url = "data:image/jpeg;base64,$([Convert]::ToBase64String($bytes))"
            }
        }
    }

    $body = @{
        model = $Model
        messages = @(
            @{
                role = 'user'
                content = $content
            }
        )
        max_tokens = 220
        temperature = 0.1
    } | ConvertTo-Json -Depth 10

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $response = Invoke-RestMethod -Uri "$EvalBaseUrl/chat/completions" -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 300
    $stopwatch.Stop()

    return [pscustomobject]@{
        WallMs = [math]::Round($stopwatch.Elapsed.TotalMilliseconds, 1)
        Content = $response.choices[0].message.content
        PromptTokens = $response.usage.prompt_tokens
        CompletionTokens = $response.usage.completion_tokens
        TotalTokens = $response.usage.total_tokens
        PromptMs = if ($response.timings.prompt_ms) { [math]::Round([double]$response.timings.prompt_ms, 1) } else { $null }
        PredictedMs = if ($response.timings.predicted_ms) { [math]::Round([double]$response.timings.predicted_ms, 1) } else { $null }
        PromptPerSecond = if ($response.timings.prompt_per_second) { [math]::Round([double]$response.timings.prompt_per_second, 1) } else { $null }
        PredictedPerSecond = if ($response.timings.predicted_per_second) { [math]::Round([double]$response.timings.predicted_per_second, 1) } else { $null }
    }
}

function ConvertFrom-ArtifactEvaluation {
    param([string]$ResponseText)

    if ([string]::IsNullOrWhiteSpace($ResponseText)) {
        return [pscustomobject]@{ ArtifactScore = 0; ArtifactSummary = 'No artifact evaluation returned.' }
    }

    $start = $ResponseText.IndexOf('{')
    $end = $ResponseText.LastIndexOf('}')
    if ($start -ge 0 -and $end -gt $start) {
        try {
            $json = $ResponseText.Substring($start, $end - $start + 1) | ConvertFrom-Json
            if ($null -ne $json) {
                return [pscustomobject]@{
                    ArtifactScore = [Math]::Max(0, [Math]::Min(100, [int]$json.artifact_score))
                    ArtifactSummary = [string]$json.artifact_summary
                }
            }
        } catch {
        }
    }

    $scoreMatch = [regex]::Match($ResponseText, '"artifact_score"\s*:\s*(\d+)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $summaryMatch = [regex]::Match($ResponseText, '"artifact_summary"\s*:\s*"(?<value>.*?)"', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Singleline)
    return [pscustomobject]@{
        ArtifactScore = if ($scoreMatch.Success) { [Math]::Max(0, [Math]::Min(100, [int]$scoreMatch.Groups[1].Value)) } else { 50 }
        ArtifactSummary = if ($summaryMatch.Success) { $summaryMatch.Groups['value'].Value } else { $ResponseText.Trim() }
    }
}

$singleEvalPrompt = @"
Rate this focus-stacked image for sharpness, haloing, and blending smoothness.
Return exactly three short bullet points and a final line formatted OVERALL: <score>/10.
"@

$artifactEvalPrompt = @"
Evaluate artifact severity in this focus-stacked image only.

Focus on:
- halos around edges
- visible seams or patchy mask boundaries
- ghosting or double edges from misalignment
- local oversharpening, ringing, or smeared regions

Return one minified JSON object only with these keys:
{"artifact_score": <integer 0-100>, "artifact_summary": "short artifact summary"}

Higher scores mean fewer visible artifacts.
"@

$comparisonPrompt = @"
Compare image 1 and image 2 as focus-stacked outputs from the same source set.
State which is better for sharpness, haloing, and blending, then finish with BETTER: image1, image2, or tie.
Keep the answer under six lines.
"@

Write-Host "`n=== Full Focus Stack Benchmark ===" -ForegroundColor Cyan
Write-Host "Eval endpoint: $EvalBaseUrl | Model: $Model | Stack runs: $Runs | Eval runs: $EvalRuns | Align: $alignBeforeStack" -ForegroundColor DarkGray
Write-Host "Custom backend optimization cycles are approximated by Laplacian pyramid levels; CUVI does not expose an equivalent cycle count." -ForegroundColor DarkGray

try {
    $null = Invoke-RestMethod -Uri "$EvalBaseUrl/models" -TimeoutSec 10
} catch {
    Write-Error "Evaluation endpoint not reachable at $EvalBaseUrl."
    return
}

$imageSets = Get-ImageSets
if ($imageSets.Count -eq 0) {
    Write-Error "No usable image sets in tests\images\."
    return
}

Push-Location $runner
dotnet build -c Release --nologo -v q 2>&1 | Out-Null
Pop-Location

$runnerBin = Join-Path $runner "bin\Release\net8.0-windows"
New-Item -ItemType Directory -Path $outputRoot -Force | Out-Null

$rows = @()
$comparisonRows = @()
$focusMetadataRows = @()
$backends = @('CUVI', 'CUSTOM')

foreach ($set in $imageSets) {
    Write-Host "`n--- Set: $($set.Name) ($($set.ImageCount) images) ---" -ForegroundColor Yellow
    $jpegOutputs = @{}
    $setFocusMetadata = Get-SetFocusMetadata -Set $set
    $focusMetadataRows += $setFocusMetadata.Rows
    $focusDistanceSummary = if ($setFocusMetadata.Summary.FocusDistanceAvailable) {
        '{0}-{1}' -f (Format-NullableNumber $setFocusMetadata.Summary.FocusDistanceMin 'F4'), (Format-NullableNumber $setFocusMetadata.Summary.FocusDistanceMax 'F4')
    } else {
        'not embedded'
    }
    $focalLengthSummary = if ($setFocusMetadata.Summary.FocalLengthAvailable) {
        if ([Math]::Abs([double]$setFocusMetadata.Summary.FocalLengthMax - [double]$setFocusMetadata.Summary.FocalLengthMin) -lt 0.000001) {
            '{0}mm' -f (Format-NullableNumber $setFocusMetadata.Summary.FocalLengthMin 'F2')
        } else {
            '{0}-{1}mm' -f (Format-NullableNumber $setFocusMetadata.Summary.FocalLengthMin 'F2'), (Format-NullableNumber $setFocusMetadata.Summary.FocalLengthMax 'F2')
        }
    } else {
        'not embedded'
    }

    foreach ($backend in $backends) {
        $dllSrc = Join-Path $root "artifacts\native-$($backend.ToLower())\Release\FocusStacker.Native.dll"
        if (-not (Test-Path $dllSrc)) {
            Write-Host "  [$backend] not built - skipping" -ForegroundColor DarkYellow
            continue
        }

        $backendRunnerExe = New-RunnerStage -Backend $backend

        $estimate = Invoke-Runner -RunnerExePath $backendRunnerExe -Arguments (Get-RunnerArgs -BaseArguments @('estimate-set', $set.FullName))
        if ($estimate.ExitCode -ne 0) {
            Write-Host "  [$backend] estimate failed" -ForegroundColor Red
            continue
        }

        $estimateText = ($estimate.Output -join "`n")
        $estimateSeconds = if ($estimateText -match 'estimate=(\d+)s') { [int]$Matches[1] } else { $null }
        $confidence = if ($estimateText -match 'confidence=(\d+)%') { [int]$Matches[1] } else { $null }
        $avgMpx = if ($estimateText -match 'avgMpx=([\d.]+)') { [double]$Matches[1] } else { $null }

        $stackTimes = @()
        $benchmarkTelemetryRuns = @()
        $lastTiff = $null
        for ($run = 1; $run -le $Runs; $run++) {
            $outTiff = Join-Path $outputRoot ("stack_{0}_{1}_run{2}.tif" -f $backend.ToLower(), $set.Name, $run)
            if (Test-Path $outTiff) { Remove-Item $outTiff -Force }
            $benchmark = Invoke-Runner -RunnerExePath $backendRunnerExe -Arguments (Get-RunnerArgs -BaseArguments @('benchmark', $set.FullName, $outTiff) -IncludeAlign $alignBeforeStack)
            if ($benchmark.ExitCode -eq 0 -and ($benchmark.Output -join "`n") -match 'elapsed=([\d.]+)ms') {
                $stackTimes += [double]$Matches[1]
                $telemetry = Get-RunnerTelemetryObject -Output $benchmark.Output
                if ($null -ne $telemetry) {
                    $benchmarkTelemetryRuns += $telemetry
                }
                $lastTiff = $outTiff
            }
        }

        if (-not $lastTiff) {
            Write-Host "  [$backend] stack failed" -ForegroundColor Red
            continue
        }

        $dimensions = Get-OutputDimensions $lastTiff
        $customCycles = if ($backend -eq 'CUSTOM') { Get-NumLevels -width $dimensions.Width -height $dimensions.Height } else { $null }
        $jpegOut = [System.IO.Path]::ChangeExtension($lastTiff, '.jpg')
        if (Test-Path $jpegOut) { Remove-Item $jpegOut -Force }
        $jpgMs = Convert-ToJpeg -TiffPath $lastTiff -JpegPath $jpegOut
        $jpegOutputs[$backend] = $jpegOut
        $deterministicMetrics = Get-DeterministicImageMetrics -ImagePath $jpegOut

        $evalWallMs = @()
        $evalPromptMs = @()
        $evalPredMs = @()
        $promptTokens = @()
        $completionTokens = @()
        $artifactScores = @()
        $artifactSummaries = @()
        $lastEvalContent = $null

        for ($evalRun = 1; $evalRun -le $EvalRuns; $evalRun++) {
            $evalResult = Invoke-OpenAiVisionEval -Prompt $singleEvalPrompt -ImagePaths @($jpegOut)
            $evalWallMs += $evalResult.WallMs
            if ($null -ne $evalResult.PromptMs) { $evalPromptMs += $evalResult.PromptMs }
            if ($null -ne $evalResult.PredictedMs) { $evalPredMs += $evalResult.PredictedMs }
            if ($null -ne $evalResult.PromptTokens) { $promptTokens += $evalResult.PromptTokens }
            if ($null -ne $evalResult.CompletionTokens) { $completionTokens += $evalResult.CompletionTokens }
            $lastEvalContent = $evalResult.Content

            $artifactResult = Invoke-OpenAiVisionEval -Prompt $artifactEvalPrompt -ImagePaths @($jpegOut)
            $artifactEvaluation = ConvertFrom-ArtifactEvaluation -ResponseText $artifactResult.Content
            $artifactScores += $artifactEvaluation.ArtifactScore
            if (-not [string]::IsNullOrWhiteSpace($artifactEvaluation.ArtifactSummary)) {
                $artifactSummaries += $artifactEvaluation.ArtifactSummary
            }
        }

        $stackAvg = [math]::Round(($stackTimes | Measure-Object -Average).Average, 1)
        $stackMin = [math]::Round(($stackTimes | Measure-Object -Minimum).Minimum, 1)
        $stackMax = [math]::Round(($stackTimes | Measure-Object -Maximum).Maximum, 1)
        $nativeTelemetry = Get-RunnerTelemetrySummary -TelemetryRuns $benchmarkTelemetryRuns
        $nativeTelemetrySummary = Format-NativeTelemetrySummary -Telemetry $nativeTelemetry

        $row = [pscustomobject]@{
            Set = $set.Name
            Backend = $backend
            Images = $set.ImageCount
            AvgMpx = if ($null -ne $avgMpx) { [math]::Round($avgMpx, 2) } else { $null }
            EstimateS = $estimateSeconds
            ConfidencePct = $confidence
            StackAvgMs = $stackAvg
            StackMinMs = $stackMin
            StackMaxMs = $stackMax
            TiffKB = [math]::Round((Get-Item $lastTiff).Length / 1KB)
            TiffToJpegMs = $jpgMs
            JpegKB = [math]::Round((Get-Item $jpegOut).Length / 1KB)
            EvalWallMs = [math]::Round(($evalWallMs | Measure-Object -Average).Average, 1)
            EvalPromptMs = if ($evalPromptMs.Count -gt 0) { [math]::Round(($evalPromptMs | Measure-Object -Average).Average, 1) } else { $null }
            EvalPredictedMs = if ($evalPredMs.Count -gt 0) { [math]::Round(($evalPredMs | Measure-Object -Average).Average, 1) } else { $null }
            PromptTokens = if ($promptTokens.Count -gt 0) { [int][math]::Round(($promptTokens | Measure-Object -Average).Average) } else { $null }
            CompletionTokens = if ($completionTokens.Count -gt 0) { [int][math]::Round(($completionTokens | Measure-Object -Average).Average) } else { $null }
            CustomPyramidLevels = $customCycles
            NativeTelemetryAvailable = $nativeTelemetry.Available
            NativeTelemetryImageCount = $nativeTelemetry.ImageCount
            NativeTelemetryPyramidLevels = $nativeTelemetry.PyramidLevels
            NativeTelemetryResizedImageCount = $nativeTelemetry.ResizedImageCount
            NativeLoadMs = $nativeTelemetry.LoadImagesMs
            NativeResizeMs = $nativeTelemetry.ResizeImagesMs
            NativePyramidMs = $nativeTelemetry.PyramidBuildMs
            NativeFocusMs = $nativeTelemetry.FocusMeasureMs
            NativeFusionMs = $nativeTelemetry.FusionMs
            NativeNormalizeMs = $nativeTelemetry.NormalizeMs
            NativeReconstructionMs = $nativeTelemetry.ReconstructionMs
            NativeDownloadMs = $nativeTelemetry.DownloadMs
            NativeExportMs = $nativeTelemetry.ExportMs
            NativeTrackedGpuPeakMiB = $nativeTelemetry.TrackedGpuPeakMiB
            NativeTrackedGpuBytesAtExitMiB = $nativeTelemetry.TrackedGpuBytesAtExitMiB
            NativeTelemetrySummary = $nativeTelemetrySummary
            FocusDistanceSummary = $focusDistanceSummary
            FocalLengthSummary = $focalLengthSummary
            SequenceIndexRange = if ($null -ne $setFocusMetadata.Summary.SequenceIndexMin) { '{0}-{1}' -f $setFocusMetadata.Summary.SequenceIndexMin, $setFocusMetadata.Summary.SequenceIndexMax } else { 'n/a' }
            DeterministicMetrics = $deterministicMetrics
            AlignBeforeStack = $alignBeforeStack
            StackRuns = $Runs
            EvalRuns = $EvalRuns
            EvalSnippet = ($lastEvalContent -split "`n" | Select-Object -First 2) -join ' '
            ArtifactScore = if ($artifactScores.Count -gt 0) { [math]::Round(($artifactScores | Measure-Object -Average).Average, 1) } else { $null }
            ArtifactSummary = if ($artifactSummaries.Count -gt 0) { $artifactSummaries[-1] } else { $null }
        }
        $rows += $row

        $line = ("  [{0}] stack avg {1} ms | tif->jpg {2} ms | eval {3} ms | artifacts {4} | detail {5} | contrast {6} | halo {7} | seam {8} | double {9} | phase {10}" -f $backend, $row.StackAvgMs, $row.TiffToJpegMs, $row.EvalWallMs, $row.ArtifactScore, $deterministicMetrics.DetailLaplacianMean, $deterministicMetrics.LocalContrastMean, $deterministicMetrics.HaloPenalty, $deterministicMetrics.SeamPatchinessPenalty, $deterministicMetrics.EdgeDoubleImageEnergy, $deterministicMetrics.LocalPhaseDisagreement)
        if ($nativeTelemetrySummary) {
            $line += " | $nativeTelemetrySummary"
        }
        Write-Host $line -ForegroundColor Green
    }

    if ($jpegOutputs.ContainsKey('CUVI') -and $jpegOutputs.ContainsKey('CUSTOM')) {
        $comparisonRuns = @()
        $lastComparison = $null
        for ($evalRun = 1; $evalRun -le $EvalRuns; $evalRun++) {
            $comparison = Invoke-OpenAiVisionEval -Prompt $comparisonPrompt -ImagePaths @($jpegOutputs['CUVI'], $jpegOutputs['CUSTOM'])
            $comparisonRuns += $comparison.WallMs
            $lastComparison = $comparison.Content
        }

        $comparisonRows += [pscustomobject]@{
            Set = $set.Name
            ComparisonEvalMs = [math]::Round(($comparisonRuns | Measure-Object -Average).Average, 1)
            ComparisonSnippet = ($lastComparison -split "`n" | Select-Object -First 3) -join ' '
        }
    }
}

$rows = Add-BackendDeterministicScores -Rows $rows

Write-Host "`n=== Stack and Evaluation Timing ===" -ForegroundColor Cyan
$rows | Sort-Object Set, Backend | Format-Table Set, Backend, Images, AvgMpx, EstimateS, ConfidencePct, StackAvgMs, TiffToJpegMs, EvalWallMs, ArtifactScore, DeterministicQualityScore, NativeLoadMs, NativePyramidMs, NativeFocusMs, NativeFusionMs, NativeTrackedGpuPeakMiB, CustomPyramidLevels -AutoSize

if ($comparisonRows.Count -gt 0) {
    Write-Host "`n=== Pairwise Evaluation Timing ===" -ForegroundColor Cyan
    $comparisonRows | Format-Table Set, ComparisonEvalMs, ComparisonSnippet -AutoSize
}

$artifactPaths = Write-BackendQualityArtifacts -Rows $rows -Comparisons $comparisonRows -FocusMetadataRows $focusMetadataRows

$jsonPath = Join-Path $outputRoot 'full-benchmark-summary.json'
$payload = [pscustomobject]@{
    generatedAt = (Get-Date).ToString('o')
    model = $Model
    evalBaseUrl = $EvalBaseUrl
    runs = $Runs
    evalRuns = $EvalRuns
    alignBeforeStack = $alignBeforeStack
    rows = $rows
    comparisons = $comparisonRows
}
$payload | ConvertTo-Json -Depth 6 | Out-File -FilePath $jsonPath -Encoding utf8

Write-Host "JSON summary saved to: $jsonPath" -ForegroundColor DarkGray
Write-Host "Matrix CSV: $($artifactPaths.MatrixCsvPath)" -ForegroundColor DarkGray
Write-Host "Focus metadata CSV: $($artifactPaths.FocusCsvPath)" -ForegroundColor DarkGray
Write-Host "Matrix Markdown: $($artifactPaths.MatrixMarkdownPath)" -ForegroundColor DarkGray
Write-Host "Heatmap Markdown: $($artifactPaths.HeatmapMarkdownPath)" -ForegroundColor DarkGray