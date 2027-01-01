# The R "answer files" must all be present and untouched.
# Standalone (JSON3 is a test-only dependency, so use a throwaway environment):
#   JULIA_PKG_OFFLINE=true julia -e 'using Pkg; Pkg.activate(temp=true); Pkg.add(["JSON3","SHA","Test"]); include("test/test_r_oracle_files.jl")'
# It also runs inside test/runtests.jl, where JSON3 is already loaded.
# A missing or changed file FAILS. Nothing here is skipped.
using Test
include(joinpath(@__DIR__, "r_oracle_utils.jl"))

# Floors, so deleting a file and its manifest line together still fails.
const R_ORACLE_MIN_DESIGN = 60
const R_ORACLE_MIN_FIT = 31

@testset "R oracle files" begin
    man = r_oracle_manifest()
    files = collect(man.files)
    n_design = count(e -> String(e.kind) == "design", files)
    n_fit = count(e -> String(e.kind) == "fit", files)
    n_data = count(e -> String(e.kind) == "fit_data", files)

    @testset "counts" begin
        @test n_design == Int(man.n_design) >= R_ORACLE_MIN_DESIGN
        @test n_fit == Int(man.n_fit) >= R_ORACLE_MIN_FIT
        @test n_data == Int(man.n_fit_data) >= 1
    end

    @testset "every listed file exists and matches its hashes" begin
        bad = String[]
        for e in files
            append!(bad, r_oracle_check_file(e))
        end
        isempty(bad) || foreach(b -> @info("R oracle problem", b), bad)
        @test isempty(bad)
    end

    @testset "no file on disk is missing from the manifest" begin
        listed = Set(String(e.file) for e in files)
        on_disk = String[]
        for sub in ("design", "fit", joinpath("fit", "_data"))
            d = r_oracle_path(sub)
            for f in readdir(d)
                endswith(f, ".json") && push!(on_disk, replace(joinpath(sub, f), "\\" => "/"))
            end
        end
        @test isempty(setdiff(on_disk, listed))
    end

    @testset "one R commit throughout" begin
        shas = Set{String}()
        for e in files
            String(e.kind) in ("design", "fit") || continue
            push!(shas, String(r_oracle_load(String(e.kind), String(e.name)).header.r_commit_sha))
        end
        @test length(shas) == 1
        @test String(man.r_commit_sha) in shas
    end

    @testset "fit cases point at data that exists with the recorded hash" begin
        data_hash = Dict(String(e.name) => String(e.file_sha256) for e in files if String(e.kind) == "fit_data")
        for e in files
            String(e.kind) == "fit" || continue
            c = r_oracle_load("fit", String(e.name))
            ref = String(c.inputs.data_ref)
            @test haskey(data_hash, ref)
            @test get(data_hash, ref, "") == String(c.inputs.data_sha256)
        end
    end

    @testset "the checker catches a missing file" begin
        ghost = (kind = "design", name = "no_such_case", file = "design/no_such_case.json",
                 file_sha256 = "0"^64, input_sha256 = "0"^64, r_commit_sha = "0"^40)
        problems = r_oracle_check_file(ghost)
        @test !isempty(problems)
        @test occursin("MISSING", problems[1])
    end

    @testset "the checker catches changed inputs" begin
        e = first(x for x in files if String(x.kind) == "design")
        text = read(r_oracle_path(String(e.file)), String)
        inputs = r_oracle_inputs_text(text)
        @test inputs !== nothing
        @test bytes2hex(sha256(codeunits(inputs))) == String(e.input_sha256)
        tampered = replace(inputs, "\"formula\":\"" => "\"formula\":\"x "; count = 1)
        @test tampered != inputs
        @test bytes2hex(sha256(codeunits(tampered))) != String(e.input_sha256)
    end

    println("R oracle files checked: $n_design design cases, $n_fit fit cases, $n_data fit data sets; ",
            "R commit $(man.r_commit_sha)")
end
