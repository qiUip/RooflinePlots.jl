"""
JSON input files for the command-line interface.
"""

import JSON

"""
    validate_json_options(options, file)

Check the type names in a JSON input file, that each of its measurements has a peak in the
same file, and that no compute type is measured more than once. Throws an error listing all
the problems found.
"""
function validate_json_options(options, file)
    types(prefix) = [
        name[(length(prefix) + 1):end] for name in keys(options) if startswith(name, prefix)
    ]
    problems = String[]
    # Hyphens are reserved for combined FLOPs measurements
    for prefix in ("peak-bw-", "measured-bw-", "peak-flops-"), type in types(prefix)
        if contains(type, "-")
            push!(problems, "\"$prefix$type\": type names cannot contain '-' (use '_' instead)")
        end
    end
    for type in types("measured-bw-")
        if !(type in types("peak-bw-"))
            push!(problems, "\"measured-bw-$type\" has no \"peak-bw-$type\"")
        end
    end
    for name in types("measured-flops-"), type in split(name, "-")
        if !(type in types("peak-flops-"))
            push!(problems, "\"measured-flops-$name\" has no \"peak-flops-$type\"")
        end
    end

    typed = [type for name in types("measured-flops-") for type in split(name, "-")]
    for type in unique(typed)
        if count(==(type), typed) > 1
            push!(problems, "$type is in more than one \"measured-flops-<TYPE>\"")
        end
    end
    if haskey(options, "measured-flops") && !isempty(typed)
        push!(problems, "\"measured-flops\" cannot be used with \"measured-flops-<TYPE>\"")
    end

    isempty(problems) || error("Invalid input file $file:\n  " * join(problems, "\n  "))
    return
end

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
        file = args[last_idx]
    else
        file = split(args[idx], "=", limit = 2)[2]
    end
    cli_args = String[args[1:(idx - 1)]; args[(last_idx + 1):end]]
    cli_names = first.(split.(cli_args, "="))

    isfile(file) || error("Input file not found: $file")
    options = JSON.parsefile(String(file))
    options isa AbstractDict || error("Input file must contain a JSON object: $file")
    # Options set to false or null count as not given
    filter!(((_, value),) -> value !== false && !isnothing(value), options)
    validate_json_options(options, file)

    file_args = String[]
    for (name, value) in options
        if "--$name" in cli_names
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
