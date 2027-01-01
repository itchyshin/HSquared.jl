# Coming from R

!!! warning "Experimental"
    The formula interface on this page is new and experimental. It was checked
    against saved answers from the R package
    [hsquared](https://itchyshin.github.io/hsquared/). R runs most of its models
    through this same Julia engine, so a match shows that the two interfaces
    agree. It is not separate evidence that the statistics are right. Read
    [Validation status](validation-status.md) before you report a number.

If you can fit a model with `hsquared` in R, you can fit it here with the same
formula. Two things change: the formula goes inside `@hs(...)`, and lists are
written `(name = value,)`.

## From two CSV files to a heritability

The example files are
[phenotypes.csv](https://github.com/itchyshin/HSquared.jl/blob/main/docs/src/assets/coming-from-r/phenotypes.csv)
and
[pedigree.csv](https://github.com/itchyshin/HSquared.jl/blob/main/docs/src/assets/coming-from-r/pedigree.csv).
They are simulated. Empty cells in the pedigree are unknown parents.

```@setup fromr
using HSquared
folder = joinpath(pkgdir(HSquared), "docs", "src", "assets", "coming-from-r")
cp(joinpath(folder, "phenotypes.csv"), "phenotypes.csv"; force = true)
cp(joinpath(folder, "pedigree.csv"), "pedigree.csv"; force = true)
```

```@example fromr
using HSquared, CSV, DataFrames

dat = CSV.read("phenotypes.csv", DataFrame)
ped = CSV.read("pedigree.csv", DataFrame)
first(dat, 3)
```

```@example fromr
fit = hsquared(@hs(weight ~ sex + age + animal(1 | id, pedigree = ped)), dat)
```

```@example fromr
heritability(fit)
```

`heritability()` gives the estimate. `summary()` adds its standard error and
interval, which are experimental:

```@example fromr
summary(fit)
```

In a script, write `display(summary(fit))` to see it.

The same analysis in R:

```r
dat <- read.csv("phenotypes.csv")
ped <- read.csv("pedigree.csv")
fit <- hsquared(weight ~ sex + age + animal(1 | id, pedigree = ped), dat)
heritability(fit)
```

Result functions return tables. Turn one into a `DataFrame` to sort or save it:

```@example fromr
bv = DataFrame(breeding_values(fit))
CSV.write("breeding_values.csv", bv)
first(sort(bv, :value; rev = true), 3)
```

## Add a second effect

R asks you to name a fitting method (a `target`) for most models beyond the basic
one. Julia picks the target when only one can fit the formula, and tells you
which one it used.

```@example fromr
fit2 = hsquared(@hs(weight ~ sex + age + animal(1 | id, pedigree = ped) +
                    common_env(1 | litter)), dat)
variance_components(fit2)
```

`heritability(fit2)` divides the animal variance by the sum of all three
components, litter included. It is a share of a different total from the one
above, so compare the two with care:

```@example fromr
heritability(fit2)
```

When more than one target fits the formula, Julia stops and lists them. Name one
as you would in R:

```julia
hsquared(formula, dat; control = hs_control(engine_control = (target = "direct_maternal",)))
```

## Two traits

Write both responses inside `cbind()`. The genetic correlation has its own
function. With a second trait `length` in the data:

```julia
fit3 = hsquared(@hs(cbind(weight, length) ~ sex + animal(1 | id, pedigree = ped)), dat)
genetic_correlation(fit3)
```

A warning that a correlation is at its limit (near 1 or -1) means that the data
do not pin it down. Standard errors may then be missing; the warning says which.

## Plots

`autoplot(fit)` draws the figures that R's `autoplot()` draws, once a plotting
package is loaded:

```julia
using CairoMakie, AlgebraOfGraphics
autoplot(fit; type = "breeding_values")
```

`autoplot_data(fit; type = "breeding_values")` gives the numbers behind a figure,
for use with any other plotting package.

## The same call in both languages

| In R | In Julia |
| :--- | :--- |
| `y ~ sex + animal(1 \| id, pedigree = ped)` | `@hs(y ~ sex + animal(1 \| id, pedigree = ped))` |
| `y ~ sex + sex:age + animal(1 \| id)` | `hs"y ~ sex + sex:age + animal(1 \| id)"` |
| `cbind(t1, t2) ~ sex + animal(1 \| id, pedigree = ped)` | `@hs(cbind(t1, t2) ~ sex + animal(1 \| id, pedigree = ped))` |
| `family = poisson()` | `family = :poisson` (as in R, the only fixed effect allowed is the intercept) |
| `hsquared(formula, data = dat)` | `hsquared(formula, dat)` |
| `hs_control(engine_control = list(iterations = 500))` | `hs_control(engine_control = (iterations = 500,))` |
| `rownames(K) <- ids` | `HSMatrix(K; rownames = ids, colnames = ids)` |
| `y ~ factor(x, levels = c("low", "high"))` | `hs"y ~ factor(x, levels = c(\"low\", \"high\"))"` |
| `TRUE`, `NA`, `NULL` | `true`, `missing`, `nothing` |
| `fit$result$heritability` | `heritability(fit)` |

Result functions keep their R names: `heritability()`, `variance_components()`,
`breeding_values()`, `fixef()`, `summary()`, `AIC()`, `logLik()`. The full list
is in the [reference](api.md).

## When to use `hs"..."`

Julia reads some R formulas in a different order. In `sex + age:sex`, Julia joins
`sex + age` before it applies `:`. `@hs` stops when that would change the model,
says why, and prints the text to paste instead:

```@example fromr
heritability(hsquared(hs"weight ~ sex + age:sex + animal(1 | id, pedigree = ped)", dat))
```

`hs"..."` always follows R's rules, so it is safe for any formula.

## First errors you may see

| Message | What to do |
| :--- | :--- |
| ``UndefVarError: `weight` not defined`` (a column name) | Put the formula inside `@hs(...)`. |
| ``UndefVarError: `list` not defined`` | Write `(name = value,)`, with the comma. |
| ``UndefVarError: `poisson` not defined`` | Write `family = :poisson`. |

## What differs from R

- **Target.** Julia may pick it for you, as above. A message names
  the one it used.
- **`BIC()`.** Julia refuses it for the fits where R's own `AIC()` refuses. R
  still returns a `BIC()` for some of those.
- **`logLik()`** returns a plain number. Use `dof(fit)` and `nobs(fit)` for the rest.
- **Unknown settings and arguments** are errors. For `engine_control`, the message
  lists the valid names.
- **Text columns** use the same fixed English-style collation as `factor()` here
  (not Julia's default string sort). R's level order follows `LC_COLLATE`, so the
  two match under typical UTF-8 locales such as `en_US.UTF-8` or `C.UTF-8`, but not
  under `C`. Use `factor(..., levels = ...)` or `HSFactor` to pin the reference.
- **Decimal ids.** If different numbers in an id column would get the same label
  (`12345678.25` and `12345678.5`), Julia stops. R joins them without a message.
- **Dates.** A date column cannot be a predictor. Turn it into a number first.
- **Functions inside a formula.** `factor()`, `ordered()`, `poly()`, `I()` and common
  arithmetic work. Without `levels`, character factor order is locale-sensitive on the
  R side (see text columns above); pass `levels` to set the reference and use `labels` to rename or
  combine levels. `ordered()` uses polynomial contrasts with an intercept. To
  treat missing values as their own category, recode them to a text label first.
  For functions such as `round()`, compute the column first.
- **The warning about experimental `cbind()` models** appears on every such fit. R
  shows it once per session.
- **Several packages at once.** `fixef`, `ranef` and `profile` are also exported by
  MixedModels.jl. If both are loaded, write `HSquared.fixef(fit)`.

Apart from the differences above, a model or result that R refuses is meant to be
refused here too, with the same advice. For example, `confint()` and `vcov()` are not available, and `dominance()` is planned but not fitted.
