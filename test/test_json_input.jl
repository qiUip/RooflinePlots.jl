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
            json = """{"num-cores": 64, "measured-flops-DP-SP": 100}"""
            @test expand(json, "--num-cores=8", input, "--measured-flops-DP-SP=200") ==
                ["--num-cores=8", "--measured-flops-DP-SP=200"]
            # The short form is a different name, but comes last and so still wins
            @test expand("""{"output": "a.png"}""", input, "-o", "b.png") ==
                ["--output=a.png", "-o", "b.png"]
        end

        @testset "Invalid input" begin
            @test_throws ErrorException("Missing value for option: --input") expand("{}", "--input")
            @test_throws ErrorException("Missing value for option: --input") expand("{}", "--input", "--quiet")
            @test_throws r"Input file not found" expand("{}", "--input=$(joinpath(dir, "none.json"))")
            @test_throws r"must contain a JSON object" expand("[1, 2]", input)
            @test_throws r"Unsupported value for \"peak-bw-DRAM\"" expand("""{"peak-bw-DRAM": {"a": 1}}""", input)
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

                write(file, """{"peak-bandwidth-DRAM": 200}""")
                @test_throws r"Unknown option.*--peak-bandwidth-DRAM=200" parse_commandline()
            finally
                append!(empty!(ARGS), original_args)
            end
        end
    end
end
