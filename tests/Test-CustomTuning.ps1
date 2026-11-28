#Requires -Version 5.1
param(
    [string]$Model = "minicpm-v:latest",
    [string]$EvalBaseUrl = "http://127.0.0.1:8082/v1",
    [string]$InputSet = "*",
    [int]$MaxDimension = 1000,
    [switch]$NoAlign,
    [int]$EnergyRadius = 7,
    [double]$BlendExponent = 6.0,
    [switch]$UseStackOrderDepthPrior,
    [ValidateSet('NearToFar', 'FarToNear')]
    [string]$StackOrderDirection = 'NearToFar',
    [double]$DepthPriorStrength = 1.5,
    [switch]$UsePreviewRegion,
    [double]$RegionXPercent = 0,
    [double]$RegionYPercent = 0,
    [double]$RegionWidthPercent = 100,
    [double]$RegionHeightPercent = 100
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$root = Split-Path $PSScriptRoot -Parent
$outputRoot = Join-Path $root 'tests\output\custom-tuning'
$runner = Join-Path $root 'tests\runner'
$runnerBin = Join-Path $runner 'bin\Release\net8.0-windows'
$imagesRoot = Join-Path $root 'tests\images'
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

function Get-HeatCell {
    param($Value)

    if ($null -eq $Value) {
        return '  n/a'
    }

    $numericValue = [double]$Value
    $glyph = if ($numericValue -lt 20) {
        '.'
    } elseif ($numericValue -lt 40) {
        ':'
    } elseif ($numericValue -lt 60) {
        '*'
    } elseif ($numericValue -lt 80) {
        '#'
    } else {
        '@'
    }

    return '{0} {1}' -f $glyph, ([math]::Round($numericValue, 1).ToString('0.0', [System.Globalization.CultureInfo]::InvariantCulture))
}

function Write-TuningMatrixArtifacts {
    param(
        [object[]]$SummaryRows,
        [object[]]$FocusMetadataRows
    )

    $matrixCsvPath = Join-Path $outputRoot 'custom-tuning-matrix.csv'
    $focusCsvPath = Join-Path $outputRoot 'custom-tuning-focus-metadata.csv'
    $matrixMdPath = Join-Path $outputRoot 'custom-tuning-matrix.md'
    $heatmapMdPath = Join-Path $outputRoot 'custom-tuning-heatmap.md'

    $SummaryRows | Export-Csv -Path $matrixCsvPath -NoTypeInformation -Encoding UTF8
    $FocusMetadataRows | Export-Csv -Path $focusCsvPath -NoTypeInformation -Encoding UTF8

    $matrixLines = New-Object System.Collections.Generic.List[string]
    $matrixLines.Add('# Custom Tuning Matrix')
    $matrixLines.Add('')
    $matrixLines.Add('| Set | Candidate | Energy | Blend | Prior | Direction | Prior Strength | LLM | Artifact | Tie | Combined | Native Load | Native Pyramid | Native Focus | Native Fusion | Native Peak MiB | Detail | Contrast | Halo | Seam | Double Edge | Phase | Focus Distance | Focal Length | Best |')
    $matrixLines.Add('| --- | --- | ---: | ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- | --- |')
    foreach ($row in $SummaryRows) {
        $matrixLines.Add(
            ('| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} | {8} | {9} | {10} | {11} | {12} | {13} | {14} | {15} | {16} | {17} | {18} | {19} | {20} | {21} | {22} | {23} | {24} |' -f
                $row.SetName,
                $row.CandidateName,
                $row.EnergyRadius,
                (Format-NullableNumber $row.BlendExponent 'F1'),
                $(if ($row.UseStackOrderDepthPrior) { 'yes' } else { 'no' }),
                $row.StackOrderDirection,
                (Format-NullableNumber $row.DepthPriorStrength 'F1'),
                (Format-NullableNumber $row.LlmScore 'F1'),
                (Format-NullableNumber $row.ArtifactScore 'F1'),
                (Format-NullableNumber $row.DeterministicTieBreakScore 'F1'),
                (Format-NullableNumber $row.CombinedScore 'F1'),
                (Format-NullableNumber $row.NativeLoadMs 'F1'),
                (Format-NullableNumber $row.NativePyramidMs 'F1'),
                (Format-NullableNumber $row.NativeFocusMs 'F1'),
                (Format-NullableNumber $row.NativeFusionMs 'F1'),
                (Format-NullableNumber $row.NativeTrackedGpuPeakMiB 'F2'),
                (Format-NullableNumber $row.DetailLaplacianMean 'F4'),
                (Format-NullableNumber $row.LocalContrastMean 'F4'),
                (Format-NullableNumber $row.HaloPenalty 'F6'),
                (Format-NullableNumber $row.SeamPatchinessPenalty 'F6'),
                (Format-NullableNumber $row.EdgeDoubleImageEnergy 'F6'),
                (Format-NullableNumber $row.LocalPhaseDisagreement 'F6'),
                $row.FocusDistanceSummary,
                $row.FocalLengthSummary,
                $(if ($row.IsBest) { 'yes' } else { '' }))
        )
    }
    $matrixLines | Set-Content -Path $matrixMdPath -Encoding UTF8

    $heatmapLines = New-Object System.Collections.Generic.List[string]
    $heatmapLines.Add('# Custom Tuning Heatmap')
    $heatmapLines.Add('')
    $heatmapLines.Add('Legend: . very low, : low, * medium, # high, @ very high.')
    $heatmapLines.Add('')
    foreach ($group in ($SummaryRows | Group-Object SetName)) {
        $heatmapLines.Add('## ' + $group.Name)
        $focusReference = $group.Group[0].FocusDistanceSummary
        $focalReference = $group.Group[0].FocalLengthSummary
        $heatmapLines.Add('')
        $heatmapLines.Add(('Focus distance: {0} | Focal length: {1}' -f $focusReference, $focalReference))
        $heatmapLines.Add('')
        $heatmapLines.Add('| Candidate | LLM | Artifact | Tie | Combined | Native Load | Native Pyramid | Native Focus | Native Fusion | Native Peak | Detail | Contrast | Halo | Seam | Double Edge | Phase | Best |')
        $heatmapLines.Add('| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |')
        foreach ($row in ($group.Group | Sort-Object SortOrder)) {
            $heatmapLines.Add(
                ('| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} | {8} | {9} | {10} | {11} | {12} | {13} | {14} | {15} | {16} |' -f
                    $row.CandidateName,
                    (Get-HeatCell $row.LlmScore),
                    (Get-HeatCell $row.ArtifactScore),
                    (Get-HeatCell $row.DeterministicTieBreakScore),
                    (Get-HeatCell $row.CombinedScore),
                    (Get-HeatCell $row.NativeLoadMs),
                    (Get-HeatCell $row.NativePyramidMs),
                    (Get-HeatCell $row.NativeFocusMs),
                    (Get-HeatCell $row.NativeFusionMs),
                    (Get-HeatCell $row.NativeTrackedGpuPeakMiB),
                    (Get-HeatCell $row.DetailRankScore),
                    (Get-HeatCell $row.ContrastRankScore),
                    (Get-HeatCell $row.HaloRankScore),
                    (Get-HeatCell $row.SeamRankScore),
                    (Get-HeatCell $row.EdgeDoubleRankScore),
                    (Get-HeatCell $row.PhaseRankScore),
                    $(if ($row.IsBest) { 'yes' } else { '' }))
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
        $frame = $decoder.Frames[0]

        $source = $frame
        if ($UsePreviewRegion) {
            $xPercent = [Math]::Max(0, [Math]::Min(99, $RegionXPercent))
            $yPercent = [Math]::Max(0, [Math]::Min(99, $RegionYPercent))
            $widthPercent = [Math]::Max(1, [Math]::Min(100, $RegionWidthPercent))
            $heightPercent = [Math]::Max(1, [Math]::Min(100, $RegionHeightPercent))

            if (($xPercent + $widthPercent) -gt 100) { $widthPercent = 100 - $xPercent }
            if (($yPercent + $heightPercent) -gt 100) { $heightPercent = 100 - $yPercent }

            $x = [int][Math]::Round(($xPercent / 100.0) * $frame.PixelWidth, [System.MidpointRounding]::AwayFromZero)
            $y = [int][Math]::Round(($yPercent / 100.0) * $frame.PixelHeight, [System.MidpointRounding]::AwayFromZero)
            $width = [Math]::Max(1, [int][Math]::Round(($widthPercent / 100.0) * $frame.PixelWidth, [System.MidpointRounding]::AwayFromZero))
            $height = [Math]::Max(1, [int][Math]::Round(($heightPercent / 100.0) * $frame.PixelHeight, [System.MidpointRounding]::AwayFromZero))

            if (($x + $width) -gt $frame.PixelWidth) { $width = $frame.PixelWidth - $x }
            if (($y + $height) -gt $frame.PixelHeight) { $height = $frame.PixelHeight - $y }

            if ($width -gt 0 -and $height -gt 0) {
                $source = New-Object System.Windows.Media.Imaging.CroppedBitmap($frame, (New-Object System.Windows.Int32Rect($x, $y, $width, $height)))
            }
        }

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
            HaloSampleCount = 0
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

    $haloPenalty = if ($haloSampleCount -gt 0) {
        $haloRatioSum / $haloSampleCount
    } else {
        0.0
    }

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

    $edgeDoubleImageEnergy = if ($edgeDoubleImageSampleCount -gt 0) {
        $edgeDoubleImageEnergySum / $edgeDoubleImageSampleCount
    } else {
        0.0
    }

    $localPhaseDisagreement = if ($phaseSampleCount -gt 0) {
        $phaseDisagreementSum / $phaseSampleCount
    } else {
        0.0
    }

    return [pscustomobject]@{
        Width = $width
        Height = $height
        DetailLaplacianMean = [math]::Round($detailMean, 4)
        DetailLaplacianStdDev = [math]::Round([Math]::Sqrt($detailVariance), 4)
        LocalContrastMean = [math]::Round(($localContrastSum / $sampleCount), 4)
        HaloPenalty = [math]::Round($haloPenalty, 6)
        HaloSampleCount = $haloSampleCount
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

function Add-DeterministicTieBreakMetrics {
    param($Evaluations)

    $successful = @($Evaluations | Where-Object { $_.MergeSucceeded })
    if ($successful.Count -eq 0) {
        return $Evaluations
    }

    $detailValues = $successful | ForEach-Object { [double]$_.DeterministicMetrics.DetailLaplacianMean }
    $contrastValues = $successful | ForEach-Object { [double]$_.DeterministicMetrics.LocalContrastMean }
    $haloValues = $successful | ForEach-Object { [double]$_.DeterministicMetrics.HaloPenalty }
    $seamValues = $successful | ForEach-Object { [double]$_.DeterministicMetrics.SeamPatchinessPenalty }
    $edgeDoubleValues = $successful | ForEach-Object { [double]$_.DeterministicMetrics.EdgeDoubleImageEnergy }
    $phaseValues = $successful | ForEach-Object { [double]$_.DeterministicMetrics.LocalPhaseDisagreement }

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

    foreach ($evaluation in $successful) {
        $detailScore = Get-NormalizedMetricValue -Value $evaluation.DeterministicMetrics.DetailLaplacianMean -Minimum $detailMin -Maximum $detailMax -HigherIsBetter $true
        $contrastScore = Get-NormalizedMetricValue -Value $evaluation.DeterministicMetrics.LocalContrastMean -Minimum $contrastMin -Maximum $contrastMax -HigherIsBetter $true
        $haloScore = Get-NormalizedMetricValue -Value $evaluation.DeterministicMetrics.HaloPenalty -Minimum $haloMin -Maximum $haloMax -HigherIsBetter $false
        $seamScore = Get-NormalizedMetricValue -Value $evaluation.DeterministicMetrics.SeamPatchinessPenalty -Minimum $seamMin -Maximum $seamMax -HigherIsBetter $false
        $edgeDoubleScore = Get-NormalizedMetricValue -Value $evaluation.DeterministicMetrics.EdgeDoubleImageEnergy -Minimum $edgeDoubleMin -Maximum $edgeDoubleMax -HigherIsBetter $false
        $phaseScore = Get-NormalizedMetricValue -Value $evaluation.DeterministicMetrics.LocalPhaseDisagreement -Minimum $phaseMin -Maximum $phaseMax -HigherIsBetter $false
        $tieBreak = [math]::Round((0.25 * $detailScore) + (0.15 * $contrastScore) + (0.15 * $haloScore) + (0.15 * $seamScore) + (0.15 * $edgeDoubleScore) + (0.15 * $phaseScore), 1)

        Add-Member -InputObject $evaluation -NotePropertyName DeterministicTieBreakScore -NotePropertyValue $tieBreak -Force
        Add-Member -InputObject $evaluation -NotePropertyName DeterministicTieBreakBreakdown -NotePropertyValue ([pscustomobject]@{
            DetailScore = [math]::Round($detailScore, 1)
            LocalContrastScore = [math]::Round($contrastScore, 1)
            HaloScore = [math]::Round($haloScore, 1)
            SeamScore = [math]::Round($seamScore, 1)
            EdgeDoubleScore = [math]::Round($edgeDoubleScore, 1)
            PhaseScore = [math]::Round($phaseScore, 1)
        }) -Force
        Add-Member -InputObject $evaluation -NotePropertyName DetailRankScore -NotePropertyValue ([math]::Round($detailScore, 1)) -Force
        Add-Member -InputObject $evaluation -NotePropertyName ContrastRankScore -NotePropertyValue ([math]::Round($contrastScore, 1)) -Force
        Add-Member -InputObject $evaluation -NotePropertyName HaloRankScore -NotePropertyValue ([math]::Round($haloScore, 1)) -Force
        Add-Member -InputObject $evaluation -NotePropertyName SeamRankScore -NotePropertyValue ([math]::Round($seamScore, 1)) -Force
        Add-Member -InputObject $evaluation -NotePropertyName EdgeDoubleRankScore -NotePropertyValue ([math]::Round($edgeDoubleScore, 1)) -Force
        Add-Member -InputObject $evaluation -NotePropertyName PhaseRankScore -NotePropertyValue ([math]::Round($phaseScore, 1)) -Force
        Add-Member -InputObject $evaluation -NotePropertyName CombinedScore -NotePropertyValue ([math]::Round((0.60 * [double]$evaluation.Score) + (0.20 * [double]$evaluation.ArtifactScore) + (0.20 * $tieBreak), 1)) -Force
    }

    foreach ($evaluation in ($Evaluations | Where-Object { -not $_.MergeSucceeded })) {
        Add-Member -InputObject $evaluation -NotePropertyName DeterministicTieBreakScore -NotePropertyValue 0.0 -Force
        Add-Member -InputObject $evaluation -NotePropertyName DeterministicTieBreakBreakdown -NotePropertyValue ([pscustomobject]@{
            DetailScore = 0.0
            LocalContrastScore = 0.0
            HaloScore = 0.0
            SeamScore = 0.0
            EdgeDoubleScore = 0.0
            PhaseScore = 0.0
        }) -Force
        Add-Member -InputObject $evaluation -NotePropertyName DetailRankScore -NotePropertyValue 0.0 -Force
        Add-Member -InputObject $evaluation -NotePropertyName ContrastRankScore -NotePropertyValue 0.0 -Force
        Add-Member -InputObject $evaluation -NotePropertyName HaloRankScore -NotePropertyValue 0.0 -Force
        Add-Member -InputObject $evaluation -NotePropertyName SeamRankScore -NotePropertyValue 0.0 -Force
        Add-Member -InputObject $evaluation -NotePropertyName EdgeDoubleRankScore -NotePropertyValue 0.0 -Force
        Add-Member -InputObject $evaluation -NotePropertyName PhaseRankScore -NotePropertyValue 0.0 -Force
        Add-Member -InputObject $evaluation -NotePropertyName CombinedScore -NotePropertyValue 0.0 -Force
    }

    return $Evaluations
}

function Get-TestImages($path) {
    Get-ChildItem $path -File | Where-Object { $_.Extension -in '.tif', '.tiff', '.dng', '.jpg', '.jpeg' }
}

function Get-ImageSets {
    if (-not (Test-Path $imagesRoot)) {
        return @()
    }

    $sets = @()
    foreach ($dir in (Get-ChildItem $imagesRoot -Directory | Sort-Object Name)) {
        $count = (Get-TestImages $dir.FullName).Count
        if ($count -ge 2) {
            $sets += [pscustomobject]@{ Name = $dir.Name; FullName = $dir.FullName; ImageCount = $count }
        }
    }

    $rootCount = (Get-TestImages $imagesRoot).Count
    if ($rootCount -ge 2) {
        $sets = @([pscustomobject]@{ Name = 'root'; FullName = $imagesRoot; ImageCount = $rootCount }) + $sets
    }

    if ($InputSet -eq '*' -or [string]::IsNullOrWhiteSpace($InputSet)) {
        return $sets
    }

    return $sets | Where-Object { $_.Name -like $InputSet }
}

function New-RunnerStage {
    $stageDir = Join-Path $outputRoot 'runner-custom-tuning'
    New-Item -ItemType Directory -Path $stageDir -Force | Out-Null
    Copy-Item (Join-Path $runnerBin '*') -Destination $stageDir -Recurse -Force

    $dllSrc = Join-Path $root 'artifacts\native-custom\Release\FocusStacker.Native.dll'
    if (-not (Test-Path $dllSrc)) {
        throw 'Custom native backend is not built. Run Build FoStack (Custom backend) first.'
    }

    Copy-Item $dllSrc -Destination (Join-Path $stageDir 'FocusStacker.Native.dll') -Force
    return Join-Path $stageDir 'TestRunner.exe'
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

function Format-NativeTelemetrySummary {
    param($Telemetry)

    if ($null -eq $Telemetry -or -not $Telemetry.available) {
        return $null
    }

    return ('load {0} | pyr {1} | focus {2} | fuse {3} | peak {4} MiB' -f
        (Format-NullableNumber $Telemetry.loadImagesMs 'F1'),
        (Format-NullableNumber $Telemetry.pyramidBuildMs 'F1'),
        (Format-NullableNumber $Telemetry.focusMeasureMs 'F1'),
        (Format-NullableNumber $Telemetry.fusionMs 'F1'),
        (Format-NullableNumber $Telemetry.trackedGpuPeakMiB 'F2'))
}

function New-Candidate {
    param(
        [string]$Name,
        [int]$SortOrder,
        [int]$CandidateEnergyRadius,
        [double]$CandidateBlendExponent,
        [bool]$CandidateUseStackOrderDepthPrior,
        [string]$CandidateStackOrderDirection,
        [double]$CandidateDepthPriorStrength
    )

    return [pscustomobject]@{
        Name = $Name
        SortOrder = $SortOrder
        Settings = [pscustomobject]@{
            EnergyRadius = $CandidateEnergyRadius
            BlendExponent = $CandidateBlendExponent
            UseStackOrderDepthPrior = $CandidateUseStackOrderDepthPrior
            StackOrderDirection = $CandidateStackOrderDirection
            DepthPriorStrength = $CandidateDepthPriorStrength
        }
    }
}

function Get-CandidateKey($candidate) {
    return '{0}|{1}|{2}|{3}|{4}' -f
        $candidate.Settings.EnergyRadius,
        ('{0:F3}' -f $candidate.Settings.BlendExponent),
        $candidate.Settings.UseStackOrderDepthPrior,
        $candidate.Settings.StackOrderDirection,
        ('{0:F3}' -f $candidate.Settings.DepthPriorStrength)
}

function Build-TuningCandidates {
    $candidates = @(
        (New-Candidate -Name 'Current settings' -SortOrder 0 -CandidateEnergyRadius $EnergyRadius -CandidateBlendExponent $BlendExponent -CandidateUseStackOrderDepthPrior $UseStackOrderDepthPrior.IsPresent -CandidateStackOrderDirection $StackOrderDirection -CandidateDepthPriorStrength $DepthPriorStrength),
        (New-Candidate -Name 'Larger energy window' -SortOrder 1 -CandidateEnergyRadius ([Math]::Min(15, $EnergyRadius + 2)) -CandidateBlendExponent $BlendExponent -CandidateUseStackOrderDepthPrior $UseStackOrderDepthPrior.IsPresent -CandidateStackOrderDirection $StackOrderDirection -CandidateDepthPriorStrength $DepthPriorStrength),
        (New-Candidate -Name 'Sharper selection' -SortOrder 2 -CandidateEnergyRadius $EnergyRadius -CandidateBlendExponent ([Math]::Min(20.0, $BlendExponent + 1.5)) -CandidateUseStackOrderDepthPrior $UseStackOrderDepthPrior.IsPresent -CandidateStackOrderDirection $StackOrderDirection -CandidateDepthPriorStrength $DepthPriorStrength),
        (New-Candidate -Name 'Depth prior near-to-far' -SortOrder 3 -CandidateEnergyRadius $EnergyRadius -CandidateBlendExponent $BlendExponent -CandidateUseStackOrderDepthPrior $true -CandidateStackOrderDirection 'NearToFar' -CandidateDepthPriorStrength ([Math]::Max($DepthPriorStrength, 1.5))),
        (New-Candidate -Name 'Depth prior far-to-near' -SortOrder 4 -CandidateEnergyRadius $EnergyRadius -CandidateBlendExponent $BlendExponent -CandidateUseStackOrderDepthPrior $true -CandidateStackOrderDirection 'FarToNear' -CandidateDepthPriorStrength ([Math]::Max($DepthPriorStrength, 1.5)))
    )

    $seen = @{}
    $deduped = @()
    foreach ($candidate in ($candidates | Sort-Object SortOrder)) {
        $key = Get-CandidateKey $candidate
        if (-not $seen.ContainsKey($key)) {
            $seen[$key] = $true
            $deduped += $candidate
        }
    }

    return $deduped
}

function Convert-ToEvaluationJpegBase64 {
    param([string]$ImagePath)

    $source = Get-PreviewBitmapSource -ImagePath $ImagePath -MaxPreviewDimension 1280
    $encoder = New-Object System.Windows.Media.Imaging.JpegBitmapEncoder
    $encoder.QualityLevel = 92
    $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($source))

    $outStream = New-Object System.IO.MemoryStream
    try {
        $encoder.Save($outStream)
        return [Convert]::ToBase64String($outStream.ToArray())
    } finally {
        $outStream.Dispose()
    }
}

function Get-EvaluationPrompt {
    return @"
You are evaluating a focus-stacked output image during an automated tuning loop.

Judge this merged image for these issues:
- far-background detail leaking over foreground detail
- halos at focus transitions
- visible seams or patchy mask boundaries
- ghosting from misalignment or motion
- obvious local over-sharpening or smearing

Return one minified JSON object only with these keys:
{"score": <integer 0-100>, "summary": "short summary", "issues": "short artifact summary"}

Rules:
- Use the actual image content.
- Do not copy placeholder text.
- The score must be an integer from 0 to 100 where higher is better.
- Use score 0 only when the image is effectively unusable.
- Keep summary and issues concise.
"@
}

function Get-ArtifactPrompt {
    return @"
You are evaluating a focus-stacked image for artifact severity only.

Focus specifically on:
- halos around edges
- visible seams or patchy mask boundaries
- ghosting or double edges from misalignment
- local oversharpening, ringing, or smeared regions

Return one minified JSON object only with these keys:
{"artifact_score": <integer 0-100>, "artifact_summary": "short artifact summary"}

Rules:
- Use the actual image content.
- Higher scores mean fewer visible artifacts.
- Use 0 only for severe, pervasive artifacts.
- Keep the summary concise.
"@
}

function Invoke-OpenAiVisionEvaluation {
    param([string]$ImagePath)

    $content = @(
        @{ type = 'text'; text = (Get-EvaluationPrompt) },
        @{ type = 'image_url'; image_url = @{ url = "data:image/jpeg;base64,$(Convert-ToEvaluationJpegBase64 -ImagePath $ImagePath)" } }
    )

    $body = @{
        model = $Model
        temperature = 0.1
        max_tokens = 220
        response_format = @{ type = 'json_object' }
        messages = @(
            @{
                role = 'user'
                content = $content
            }
        )
    } | ConvertTo-Json -Depth 10

    $response = Invoke-RestMethod -Uri "$EvalBaseUrl/chat/completions" -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 300
    return $response.choices[0].message.content
}

function Invoke-OpenAiArtifactEvaluation {
    param([string]$ImagePath)

    $content = @(
        @{ type = 'text'; text = (Get-ArtifactPrompt) },
        @{ type = 'image_url'; image_url = @{ url = "data:image/jpeg;base64,$(Convert-ToEvaluationJpegBase64 -ImagePath $ImagePath)" } }
    )

    $body = @{
        model = $Model
        temperature = 0.1
        max_tokens = 160
        response_format = @{ type = 'json_object' }
        messages = @(
            @{
                role = 'user'
                content = $content
            }
        )
    } | ConvertTo-Json -Depth 10

    $response = Invoke-RestMethod -Uri "$EvalBaseUrl/chat/completions" -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 300
    return $response.choices[0].message.content
}

function ConvertFrom-MergedOutputEvaluation {
    param([string]$ResponseText)

    if ([string]::IsNullOrWhiteSpace($ResponseText)) {
        return [pscustomobject]@{ Score = 0; Summary = 'No evaluation returned.'; Issues = 'The model provider returned an empty response.' }
    }

    $start = $ResponseText.IndexOf('{')
    $end = $ResponseText.LastIndexOf('}')
    if ($start -ge 0 -and $end -gt $start) {
        try {
            $json = $ResponseText.Substring($start, $end - $start + 1) | ConvertFrom-Json
            if ($null -ne $json) {
                $issues = if ($json.issues -is [System.Array]) {
                    ($json.issues -join '; ')
                } else {
                    [string]$json.issues
                }

                return [pscustomobject]@{
                    Score = [Math]::Max(0, [Math]::Min(100, [int]$json.score))
                    Summary = [string]$json.summary
                    Issues = $issues
                }
            }
        } catch {
        }
    }

    $scoreMatch = [regex]::Match($ResponseText, '"score"\s*:\s*(\d+)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $summaryMatch = [regex]::Match($ResponseText, '"summary"\s*:\s*"(?<value>.*?)"', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Singleline)
    $issuesMatch = [regex]::Match($ResponseText, '"issues"\s*:\s*(?<value>".*?"|\[.*?\])', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if ($scoreMatch.Success -or $summaryMatch.Success -or $issuesMatch.Success) {
        $issues = if ($issuesMatch.Success) { $issuesMatch.Groups['value'].Value.Trim('"') } else { $ResponseText.Trim() }
        return [pscustomobject]@{
            Score = if ($scoreMatch.Success) { [Math]::Max(0, [Math]::Min(100, [int]$scoreMatch.Groups[1].Value)) } else { 50 }
            Summary = if ($summaryMatch.Success) { $summaryMatch.Groups['value'].Value } else { $ResponseText.Trim() }
            Issues = $issues
        }
    }

    return [pscustomobject]@{
        Score = 50
        Summary = $ResponseText.Trim()
        Issues = $ResponseText.Trim()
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

function Get-RunnerArguments {
    param(
        [string]$InputDirectory,
        [string]$OutputPath,
        $Candidate
    )

    $runnerArguments = @(
        'benchmark',
        $InputDirectory,
        $OutputPath,
        '--max-dimension',
        "$MaxDimension",
        '--energy-radius',
        "$($Candidate.Settings.EnergyRadius)",
        '--blend-exponent',
        "$($Candidate.Settings.BlendExponent)",
        '--stack-order-direction',
        $Candidate.Settings.StackOrderDirection,
        '--depth-prior-strength',
        "$($Candidate.Settings.DepthPriorStrength)"
    )

    if ($alignBeforeStack) {
        $runnerArguments += '--align'
    }

    if ($Candidate.Settings.UseStackOrderDepthPrior) {
        $runnerArguments += '--use-stack-order-depth-prior'
    }

    return $runnerArguments
}

Write-Host "`n=== Headless Custom Tuning ===" -ForegroundColor Cyan
Write-Host "Eval endpoint: $EvalBaseUrl | Model: $Model | InputSet: $InputSet | Align: $alignBeforeStack" -ForegroundColor DarkGray

try {
    $null = Invoke-RestMethod -Uri "$EvalBaseUrl/models" -TimeoutSec 10
} catch {
    Write-Error "Evaluation endpoint not reachable at $EvalBaseUrl."
    return
}

$imageSets = Get-ImageSets
if ($imageSets.Count -eq 0) {
    Write-Error "No usable image sets matched '$InputSet' under tests\images\."
    return
}

Push-Location $runner
dotnet build -c Release --nologo -v q 2>&1 | Out-Null
Pop-Location

New-Item -ItemType Directory -Path $outputRoot -Force | Out-Null
$runnerExe = New-RunnerStage
$candidates = Build-TuningCandidates
$summary = @()
$matrixRows = @()
$focusMetadataRows = @()

foreach ($set in $imageSets) {
    Write-Host "`n[$($set.Name)] testing $($candidates.Count) candidate(s)..." -ForegroundColor Yellow
    $setOutputDir = Join-Path $outputRoot $set.Name
    New-Item -ItemType Directory -Path $setOutputDir -Force | Out-Null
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

    $evaluations = @()
    for ($index = 0; $index -lt $candidates.Count; $index++) {
        $candidate = $candidates[$index]
        $candidateOutput = Join-Path $setOutputDir ("candidate_{0:D2}.jpg" -f $index)
        $arguments = Get-RunnerArguments -InputDirectory $set.FullName -OutputPath $candidateOutput -Candidate $candidate

        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        $merge = Invoke-Runner -RunnerExePath $runnerExe -Arguments $arguments
        $stopwatch.Stop()

        if ($merge.ExitCode -ne 0) {
            $evaluations += [pscustomobject]@{
                CandidateName = $candidate.Name
                SortOrder = $candidate.SortOrder
                Settings = $candidate.Settings
                MergeSucceeded = $false
                MergeWallMs = [math]::Round($stopwatch.Elapsed.TotalMilliseconds, 1)
                Score = 0
                Summary = 'Merge failed during tuning.'
                Issues = ($merge.Output -join [Environment]::NewLine)
                OutputPath = $candidateOutput
            }
            Write-Host ("  {0}: merge failed" -f $candidate.Name) -ForegroundColor Red
            continue
        }

        $evaluationText = Invoke-OpenAiVisionEvaluation -ImagePath $candidateOutput
        $evaluation = ConvertFrom-MergedOutputEvaluation -ResponseText $evaluationText
        $artifactText = Invoke-OpenAiArtifactEvaluation -ImagePath $candidateOutput
        $artifactEvaluation = ConvertFrom-ArtifactEvaluation -ResponseText $artifactText
        $nativeTelemetry = Get-RunnerTelemetryObject -Output $merge.Output
        $nativeTelemetrySummary = Format-NativeTelemetrySummary -Telemetry $nativeTelemetry
        $deterministicMetrics = Get-DeterministicImageMetrics -ImagePath $candidateOutput
        $evaluations += [pscustomobject]@{
            CandidateName = $candidate.Name
            SortOrder = $candidate.SortOrder
            Settings = $candidate.Settings
            MergeSucceeded = $true
            MergeWallMs = [math]::Round($stopwatch.Elapsed.TotalMilliseconds, 1)
            Score = $evaluation.Score
            Summary = $evaluation.Summary
            Issues = $evaluation.Issues
            ArtifactScore = $artifactEvaluation.ArtifactScore
            ArtifactSummary = $artifactEvaluation.ArtifactSummary
            NativeTelemetryAvailable = if ($null -ne $nativeTelemetry) { [bool]$nativeTelemetry.available } else { $false }
            NativeLoadMs = if ($null -ne $nativeTelemetry) { [double]$nativeTelemetry.loadImagesMs } else { $null }
            NativePyramidMs = if ($null -ne $nativeTelemetry) { [double]$nativeTelemetry.pyramidBuildMs } else { $null }
            NativeFocusMs = if ($null -ne $nativeTelemetry) { [double]$nativeTelemetry.focusMeasureMs } else { $null }
            NativeFusionMs = if ($null -ne $nativeTelemetry) { [double]$nativeTelemetry.fusionMs } else { $null }
            NativeTrackedGpuPeakMiB = if ($null -ne $nativeTelemetry) { [double]$nativeTelemetry.trackedGpuPeakMiB } else { $null }
            NativeTelemetrySummary = $nativeTelemetrySummary
            DeterministicMetrics = $deterministicMetrics
            OutputPath = $candidateOutput
        }

        $line = ("  {0}: llm {1}/100 | artifacts {2}/100 | detail {3} | contrast {4} | halo {5} | seam {6} | double {7} | phase {8} | {9} ms" -f $candidate.Name, $evaluation.Score, $artifactEvaluation.ArtifactScore, $deterministicMetrics.DetailLaplacianMean, $deterministicMetrics.LocalContrastMean, $deterministicMetrics.HaloPenalty, $deterministicMetrics.SeamPatchinessPenalty, $deterministicMetrics.EdgeDoubleImageEnergy, $deterministicMetrics.LocalPhaseDisagreement, [math]::Round($stopwatch.Elapsed.TotalMilliseconds, 1))
        if ($nativeTelemetrySummary) {
            $line += " | $nativeTelemetrySummary"
        }
        Write-Host $line -ForegroundColor DarkGray
    }

    $evaluations = Add-DeterministicTieBreakMetrics -Evaluations $evaluations

    $best = $evaluations |
        Sort-Object @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'ArtifactScore'; Descending = $true }, @{ Expression = 'DeterministicTieBreakScore'; Descending = $true }, @{ Expression = 'SortOrder'; Descending = $false } |
        Select-Object -First 1

    $setSummary = [pscustomobject]@{
        SetName = $set.Name
        InputDirectory = $set.FullName
        ImageCount = $set.ImageCount
        FocusMetadata = $setFocusMetadata.Summary
        BaseSettings = [pscustomobject]@{
            AlignBeforeStack = $alignBeforeStack
            EnergyRadius = $EnergyRadius
            BlendExponent = $BlendExponent
            UseStackOrderDepthPrior = $UseStackOrderDepthPrior.IsPresent
            StackOrderDirection = $StackOrderDirection
            DepthPriorStrength = $DepthPriorStrength
        }
        BestCandidate = $best
        Candidates = $evaluations
    }
    $summary += $setSummary

    foreach ($evaluation in $evaluations) {
        $matrixRows += [pscustomobject]@{
            SetName = $set.Name
            CandidateName = $evaluation.CandidateName
            SortOrder = $evaluation.SortOrder
            EnergyRadius = $evaluation.Settings.EnergyRadius
            BlendExponent = $evaluation.Settings.BlendExponent
            UseStackOrderDepthPrior = $evaluation.Settings.UseStackOrderDepthPrior
            StackOrderDirection = $evaluation.Settings.StackOrderDirection
            DepthPriorStrength = $evaluation.Settings.DepthPriorStrength
            MergeSucceeded = $evaluation.MergeSucceeded
            MergeWallMs = $evaluation.MergeWallMs
            LlmScore = $evaluation.Score
            ArtifactScore = $evaluation.ArtifactScore
            ArtifactSummary = $evaluation.ArtifactSummary
            DeterministicTieBreakScore = $evaluation.DeterministicTieBreakScore
            CombinedScore = $evaluation.CombinedScore
            NativeTelemetryAvailable = $evaluation.NativeTelemetryAvailable
            NativeLoadMs = $evaluation.NativeLoadMs
            NativePyramidMs = $evaluation.NativePyramidMs
            NativeFocusMs = $evaluation.NativeFocusMs
            NativeFusionMs = $evaluation.NativeFusionMs
            NativeTrackedGpuPeakMiB = $evaluation.NativeTrackedGpuPeakMiB
            NativeTelemetrySummary = $evaluation.NativeTelemetrySummary
            DetailLaplacianMean = $evaluation.DeterministicMetrics.DetailLaplacianMean
            LocalContrastMean = $evaluation.DeterministicMetrics.LocalContrastMean
            HaloPenalty = $evaluation.DeterministicMetrics.HaloPenalty
            SeamPatchinessPenalty = $evaluation.DeterministicMetrics.SeamPatchinessPenalty
            EdgeDoubleImageEnergy = $evaluation.DeterministicMetrics.EdgeDoubleImageEnergy
            LocalPhaseDisagreement = $evaluation.DeterministicMetrics.LocalPhaseDisagreement
            DetailRankScore = $evaluation.DetailRankScore
            ContrastRankScore = $evaluation.ContrastRankScore
            HaloRankScore = $evaluation.HaloRankScore
            SeamRankScore = $evaluation.SeamRankScore
            EdgeDoubleRankScore = $evaluation.EdgeDoubleRankScore
            PhaseRankScore = $evaluation.PhaseRankScore
            Summary = $evaluation.Summary
            Issues = $evaluation.Issues
            OutputPath = $evaluation.OutputPath
            FocusDistanceSummary = $focusDistanceSummary
            FocalLengthSummary = $focalLengthSummary
            SequenceIndexRange = if ($null -ne $setFocusMetadata.Summary.SequenceIndexMin) { '{0}-{1}' -f $setFocusMetadata.Summary.SequenceIndexMin, $setFocusMetadata.Summary.SequenceIndexMax } else { 'n/a' }
            IsBest = ($evaluation.CandidateName -eq $best.CandidateName)
        }
    }

    Write-Host ("Best for {0}: {1} (llm {2}/100, artifacts {3}/100, tie-break {4})" -f $set.Name, $best.CandidateName, $best.Score, $best.ArtifactScore, $best.DeterministicTieBreakScore) -ForegroundColor Green
}

$artifactPaths = Write-TuningMatrixArtifacts -SummaryRows $matrixRows -FocusMetadataRows $focusMetadataRows

$summaryPath = Join-Path $outputRoot 'custom-tuning-summary.json'
$summary | ConvertTo-Json -Depth 8 | Set-Content -Path $summaryPath -Encoding UTF8
Write-Host "`nSaved summary: $summaryPath" -ForegroundColor Cyan
Write-Host "Matrix CSV: $($artifactPaths.MatrixCsvPath)" -ForegroundColor DarkGray
Write-Host "Focus metadata CSV: $($artifactPaths.FocusCsvPath)" -ForegroundColor DarkGray
Write-Host "Matrix Markdown: $($artifactPaths.MatrixMarkdownPath)" -ForegroundColor DarkGray
Write-Host "Heatmap Markdown: $($artifactPaths.HeatmapMarkdownPath)" -ForegroundColor DarkGray
