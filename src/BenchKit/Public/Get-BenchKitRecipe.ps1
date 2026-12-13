function Get-BenchKitRecipe {
    <#
    .SYNOPSIS
    Lists recipes from data/recipes.json, with your class's recipeOverrides applied.

    .DESCRIPTION
    A profile's recipeOverrides look like { "quick": { "yc-stress": { "durationSec": 600 } } }:
    recipe id, then step id, then the step fields to replace. The recipe-level "pass"
    block can be overridden the same way under the key "pass".

    .EXAMPLE
    Get-BenchKitRecipe | Format-Table Id, Name, Description

    .EXAMPLE
    (Get-BenchKitRecipe -Id standard).Steps | Format-Table id, kind, test, size, durationSec
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string[]]$Id,
        [object]$Class
    )

    $recipes = @((Read-BenchKitData -RelativePath 'recipes.json').recipes)
    if ($Id) {
        foreach ($missing in @($Id | Where-Object { $recipes.id -notcontains $_ })) {
            throw "Unknown recipe '$missing'. Known recipes: $($recipes.id -join ', ')"
        }
        $recipes = @($recipes | Where-Object { $Id -contains $_.id })
    }
    $overrides = $null
    if ($Class) { $overrides = Get-BenchKitValue (Get-BenchKitValue $Class 'Profile' $null) 'recipeOverrides' $null }

    foreach ($r in $recipes) {
        $ro = Get-BenchKitValue $overrides $r.id $null
        $pass = Merge-BenchKitObject -Base $r.pass -Override (Get-BenchKitValue $ro 'pass' $null)
        $steps = @(foreach ($s in $r.steps) { Merge-BenchKitObject -Base $s -Override (Get-BenchKitValue $ro $s.id $null) })
        [pscustomobject]@{
            Id          = $r.id
            Name        = $r.name
            Description = $r.description
            Pass        = $pass
            Steps       = $steps
            Overridden  = [bool]$ro
        }
    }
}

function Merge-BenchKitObject {
    # Shallow copy of Base with Override's properties replacing or adding fields.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][object]$Base,
        [AllowNull()][object]$Override
    )

    $h = [ordered]@{}
    if ($Base) { foreach ($p in $Base.PSObject.Properties) { $h[$p.Name] = $p.Value } }
    if ($Override) { foreach ($p in $Override.PSObject.Properties) { if ($p.Name -ne 'id') { $h[$p.Name] = $p.Value } } }
    [pscustomobject]$h
}
