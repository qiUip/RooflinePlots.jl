# Unit tests for json_input.jl

@testset "JSON input" begin
    mktempdir() do dir
        file = joinpath(dir, "options.json")
        expand(json, args...) = (write(file, json); RooflinePlots.expand_json_input([args...]))
        input = "--input=$file"

        @testset "Without --input, arguments are unchanged" begin
            @test RooflinePlots.expand_json_input(["--quiet", "-o", "a.png"]) == ["--quiet", "-o", "a.png"]
        end

        @testset "Values become options" begin
            for (json, expected) in (
                    ("""{"peak-bw-DRAM": 204.8}""", ["--peak-bw-DRAM=204.8"]),
                    ("""{"num-cores": 64}""", ["--num-cores=64"]),
                    ("""{"app-name": "My App"}""", ["--app-name=My App"]),
                    ("""{"mem-colors": ["red", "#FF5733"]}""", ["--mem-colors=red,#FF5733"]),
                    ("""{"quiet": true}""", ["--quiet"]),
                    ("""{"quiet": false, "output": null}""", String[]),
                )
                @test expand(json, input) == expected
                @test expand(json, "--input", file) == expected
            end
        end

        @testset "The command line takes precedence" begin
            json = """{"num-cores": 64, "peak-flops-DP": 500, "measured-flops-DP": 100}"""
            @test expand(json, "--num-cores=8", input, "--measured-flops-DP=200") ==
                ["--peak-flops-DP=500", "--num-cores=8", "--measured-flops-DP=200"]
            # The short form is a different name, but comes last and so still wins
            @test expand("""{"output": "a.png"}""", input, "-o", "b.png") ==
                ["--output=a.png", "-o", "b.png"]
        end

        @testset "Paths containing --input=" begin
            mkpath(joinpath(dir, "run--input=baseline"))
            path = joinpath(dir, "run--input=baseline", "options.json")
            write(path, """{"num-cores": 64}""")
            @test RooflinePlots.expand_json_input(["--input=$path"]) == ["--num-cores=64"]
            @test RooflinePlots.expand_json_input(["--input", path]) == ["--num-cores=64"]
        end

        @testset "false and null count as not given" begin
            for value in ("false", "null")
                json = """{"peak-flops-DP": 2, "measured-flops-DP": 1, "measured-flops": $value}"""
                @test sort(expand(json, input)) == ["--measured-flops-DP=1", "--peak-flops-DP=2"]
                json = """{"peak-bw-L3": $value, "measured-bw-L3": 1}"""
                @test_throws r"\"measured-bw-L3\" has no \"peak-bw-L3\"" expand(json, input, "--peak-bw-L3=5")
            end
            # Zero is a value, left for the command-line checks to reject
            @test expand("""{"num-cores": 0}""", input) == ["--num-cores=0"]
        end

        @testset "Invalid input" begin
            @test_throws ErrorException("Missing value for option: --input") expand("{}", "--input")
            @test_throws ErrorException("Missing value for option: --input") expand("{}", "--input", "--quiet")
            @test_throws r"Input file not found" expand("{}", "--input=$(joinpath(dir, "none.json"))")
            @test_throws r"must contain a JSON object" expand("[1, 2]", input)
            @test_throws r"Unsupported value for \"peak-bw-DRAM\"" expand("""{"peak-bw-DRAM": {"a": 1}}""", input)
        end

        @testset "The file is validated on its own" begin
            for (json, problem) in (
                    ("""{"measured-bw-L3": 1}""", "\"measured-bw-L3\" has no \"peak-bw-L3\""),
                    (
                        """{"peak-flops-DP": 2, "measured-flops-DP-SP": 1}""",
                        "\"measured-flops-DP-SP\" has no \"peak-flops-SP\"",
                    ),
                    (
                        """{"peak-flops-DP": 2, "measured-flops": 1, "measured-flops-DP": 1}""",
                        "\"measured-flops\" cannot be used with \"measured-flops-<TYPE>\"",
                    ),
                    (
                        """{"peak-flops-DP": 2, "measured-flops-DP": 1, "measured-flops-DP-SP": 1}""",
                        "DP is in more than one \"measured-flops-<TYPE>\"",
                    ),
                    ("""{"peak-bw-L3-A": 1}""", "\"peak-bw-L3-A\": type names cannot contain '-'"),
                    ("""{"peak-flops-DP-A": 1}""", "\"peak-flops-DP-A\": type names cannot contain '-'"),
                )
                # A peak on the command line does not make up for one missing from the file
                err = @test_throws ErrorException expand(json, input, "--peak-bw-L3=5", "--peak-flops-SP=5")
                @test occursin("Invalid input file $file", err.value.msg)
                @test occursin(problem, err.value.msg)
            end
        end

        @testset "An empty file is an error, not a request for help" begin
            write(file, "{}")
            # Showing help calls exit(0), which would end the test run, so use a separate process
            code = "using RooflinePlots; RooflinePlots.run_cli()"
            cmd = `$(Base.julia_cmd()) --project=$(Base.active_project()) -e $code -- $input`
            err = IOBuffer()
            process = run(pipeline(ignorestatus(cmd), stdout = devnull, stderr = err))
            @test process.exitcode == 1
            @test occursin("no compute peak", String(take!(err)))
        end

        @testset "Parsed like command-line options" begin
            original_args = copy(ARGS)
            try
                write(
                    file,
                    """
                    {
                        "peak-bw-DRAM": 200, "measured-bw-DRAM": 100,
                        "peak-flops-DP": 1000, "peak-flops-SP": 2000, "measured-flops-DP-SP": 500,
                        "peak-flops-INT8": 4000,
                        "num-cores": 64, "hide-ridges": true, "mem-colors": ["red", "blue"]
                    }
                    """,
                )
                append!(empty!(ARGS), [input, "--num-cores=8"])
                args = parse_commandline()
                @test args["memory_specs"]["DRAM"] == (peak = 200.0, measured = 100.0)
                @test args["combined_flops_groups"] == [(["DP", "SP"], 500.0)]
                @test args["num_cores"] == 8
                @test args["hide_ridges"]
                @test args["mem_colors"] == [:red, :blue]
                @test ARGS == [input, "--num-cores=8"]

                # Measurements on the command line are checked against peaks from the file
                append!(empty!(ARGS), [input, "--measured-flops-INT8=800"])
                @test isnothing(RooflinePlots.validate_measurements(parse_commandline()))
                append!(empty!(ARGS), [input, "--measured-bw-L3=50"])
                @test_throws r"--measured-bw-L3 requires --peak-bw-L3" RooflinePlots.validate_measurements(
                    parse_commandline()
                )

                write(file, """{"peak-bandwidth-DRAM": 200}""")
                @test_throws r"Unknown option.*--peak-bandwidth-DRAM=200" parse_commandline()
            finally
                append!(empty!(ARGS), original_args)
            end
        end
    end
end
