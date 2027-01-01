# R's order of text factor levels. Usage: Rscript tools/r_oracle/collation.R LABELS_OUT LEVELS_OUT
# test/fixtures/r_oracle/collation/levels.json is a random subset of LEVELS_OUT, in order.
set.seed(20261222); ch <- c(letters, LETTERS, 0:9, strsplit("_-,;:!?.'\"()[]{}@*/\\&#%`^+<=>|~$ ","")[[1]])
w <- replicate(4000, paste(sample(ch, sample(1:6,1), TRUE, prob=c(rep(3,62),rep(1,length(ch)-62))), collapse="")); w <- c(w, "\u00e9a","ea","eb","\u00c9a","Ea","na\u00efve","naive","naivf")
w <- unique(w); w <- w[trimws(w)==w & nzchar(w)]; writeLines(enc2utf8(w), commandArgs(TRUE)[1]); writeLines(enc2utf8(levels(factor(w))), commandArgs(TRUE)[2])
