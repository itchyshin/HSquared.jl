# Shared loader for the R "answer files" in test/fixtures/r_oracle/.
# JSON is read with JSON3 (a test dependency, the same reader as
# test/test_payload_v2_parity.jl); JSON is not a dependency of the package.
#
# File layout (written by tools/r_oracle/*.R): one top-level key per line.
# The line that starts with `"inputs":` holds compact JSON, and the header's
# `input_sha256` is the SHA-256 of exactly that JSON text.

using JSON3
using SHA

const R_ORACLE_DIR = joinpath(@__DIR__, "fixtures", "r_oracle")

r_oracle_path(parts...) = joinpath(R_ORACLE_DIR, parts...)

"The text of the `inputs` line, byte for byte, without the key and the trailing comma."
function r_oracle_inputs_text(text::AbstractString)
    for line in eachline(IOBuffer(text))
        if startswith(line, "\"inputs\":")
            body = line[length("\"inputs\":")+1:end]
            return endswith(body, ",") ? body[1:end-1] : body
        end
    end
    return nothing
end

"Parsed manifest: the list of files that must exist. A missing manifest is an error."
function r_oracle_manifest()
    p = r_oracle_path("manifest.json")
    isfile(p) || error("R oracle manifest missing: $p (run tools/r_oracle/manifest.R)")
    return JSON3.read(read(p, String))
end

"""
    r_oracle_check_file(rel, entry) -> Vector{String}

Return a list of problems for one manifest entry (empty when the file is fine):
the file must exist, its bytes must hash to the recorded `file_sha256`, and for
case files the `inputs` text must hash to the header's `input_sha256`.
A missing file is a problem, never a skip.
"""
function r_oracle_check_file(entry)
    problems = String[]
    path = r_oracle_path(String(entry.file))
    if !isfile(path)
        push!(problems, "MISSING file $(entry.file)")
        return problems
    end
    bytes = read(path)
    bytes2hex(sha256(bytes)) == String(entry.file_sha256) ||
        push!(problems, "file hash mismatch for $(entry.file)")
    if String(entry.kind) in ("design", "fit")
        text = String(copy(bytes))
        inputs = r_oracle_inputs_text(text)
        if inputs === nothing
            push!(problems, "no inputs line in $(entry.file)")
        else
            parsed = JSON3.read(text)
            hdr_hash = String(parsed.header.input_sha256)
            bytes2hex(sha256(codeunits(inputs))) == hdr_hash ||
                push!(problems, "inputs hash mismatch in $(entry.file)")
            hdr_hash == String(entry.input_sha256) ||
                push!(problems, "manifest input hash differs from file header in $(entry.file)")
            String(parsed.header.r_commit_sha) == String(entry.r_commit_sha) ||
                push!(problems, "R commit differs between manifest and header in $(entry.file)")
        end
    end
    return problems
end

"Load one case file: `(header, inputs, answers)` as JSON3 objects."
function r_oracle_load(kind::AbstractString, name::AbstractString)
    p = r_oracle_path(kind, name * ".json")
    isfile(p) || error("R oracle file missing: $p")
    j = JSON3.read(read(p, String))
    return (header = j.header, inputs = j.inputs, answers = j.answers)
end
