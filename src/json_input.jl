"""
JSON input files for the command-line interface.
"""

import JSON

"""
    expand_json_input(args) -> Vector{String}

Replace `--input=<file>` in `args` with the options stored in that JSON file.

Each key is an option name without the leading `--`. Options also given on the command line
take precedence over the file.
"""
function expand_json_input(args)
    idx = findfirst(arg -> arg == "--input" || startswith(arg, "--input="), args)
    isnothing(idx) && return String.(args)

    last_idx = idx
    if args[idx] == "--input"
        last_idx += 1
        if last_idx > length(args) || startswith(args[last_idx], "-")
            error("Missing value for option: --input")
        end
    end
    file = last(split(args[last_idx], "--input="))
    cli_args = String[args[1:(idx - 1)]; args[(last_idx + 1):end]]
    cli_names = first.(split.(cli_args, "="))

    isfile(file) || error("Input file not found: $file")
    options = JSON.parsefile(String(file))
    options isa AbstractDict || error("Input file must contain a JSON object: $file")

    file_args = String[]
    for (name, value) in options
        if "--$name" in cli_names || value === false || isnothing(value)
            continue
        elseif value === true
            push!(file_args, "--$name")
        elseif value isa Union{Real, AbstractString}
            push!(file_args, "--$name=$value")
        elseif value isa AbstractVector
            push!(file_args, "--$name=$(join(value, ","))")
        else
            error("Unsupported value for \"$name\" in $file")
        end
    end
    return [file_args; cli_args]
end
