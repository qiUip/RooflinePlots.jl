"""
Configuration module for converting user parameters to Roofline configuration.
"""

"""
Default color palettes for memory levels (cool tones) and compute types (warm tones).
"""
const MEMORY_COLORS =
    [:blue, :darkgreen, :purple, :teal, :navy, :indigo, :steelblue, :darkslateblue]
const COMPUTE_COLORS =
    [:red, :darkorange, :brown, :crimson, :chocolate, :firebrick, :maroon, :sienna]

"""
    parse_color(color_str::AbstractString) -> Union{Symbol, String}

Parse a color string. Supports color names ("red", "blue") and hex colors ("#FF5733").
"""
function parse_color(color_str::AbstractString)
    # Trim whitespace
    color_str = strip(color_str)

    # Check if it's a hex color (starts with #)
    if startswith(color_str, "#")
        # Validate hex format: #RGB or #RRGGBB
        hex_part = color_str[2:end]
        if length(hex_part) == 3 || length(hex_part) == 6
            # Check if all characters are valid hex digits
            if all(c -> c in "0123456789ABCDEFabcdef", hex_part)
                return String(color_str)  # Convert SubString to String for hex colors
            end
        end
        error("Invalid hex color format: $color_str. Expected #RGB or #RRGGBB.")
    end

    # Otherwise, treat as color name and convert to symbol
    # Basic validation: check for reasonable color name (alphanumeric + common chars)
    if isempty(color_str) || !all(c -> isletter(c) || isdigit(c), color_str)
        error(
            "Invalid color name: $color_str. Color names should contain only letters and digits.",
        )
    end

    return Symbol(lowercase(color_str))
end

"""
    parse_color_palette(palette_str::AbstractString) -> Vector{Union{Symbol, String}}

Parse a comma-separated color palette string (e.g., "red,blue,#FF5733").
"""
function parse_color_palette(palette_str::AbstractString)
    colors = Union{Symbol, String}[]
    color_strs = split(palette_str, ",")

    if isempty(color_strs) || all(isempty ∘ strip, color_strs)
        error("Color palette cannot be empty")
    end

    for color_str in color_strs
        color_str = strip(color_str)
        if !isempty(color_str)
            push!(colors, parse_color(color_str))
        end
    end

    return colors
end

"""
    assign_colors!(items::Vector{T}, user_colors, default_palette, constructor)

Assign colors to items from user palette or default palette, reconstructing items with assigned colors.
"""
function assign_colors!(
        items::Vector{T},
        user_colors,
        default_palette,
        constructor,
    ) where {T}
    for (i, item) in enumerate(items)
        color = if !isnothing(user_colors) && i <= length(user_colors)
            user_colors[i]
        else
            color_idx = mod1(i, length(default_palette))
            default_palette[color_idx]
        end
        items[i] = constructor(item, color)
    end
    return
end

"""
    get_measured_flops(params::RooflineParams, compute_name::String) -> Union{Float64, Nothing}

Retrieve measured FLOPS value for a compute type (checks individual, combined, and group measurements).
"""
function get_measured_flops(params::RooflineParams, compute_name::String)
    # Check if this compute type has a specific measurement
    if haskey(params.compute_specs, compute_name)
        measured = params.compute_specs[compute_name].measured
        if !isnothing(measured)
            return measured
        end
    end

    # Check if there's a combined measurement for all types
    if !isnothing(params.combined_flops)
        return params.combined_flops
    end

    # Check if this type is in a combined group
    for (types, value) in params.combined_flops_groups
        if compute_name in types
            return value
        end
    end

    return nothing
end


"""
    validate_params(params::RooflineParams)

Check that the parameters describe a valid setup, whatever their source. Throws an error
listing all the problems found:

- no memory or compute peak, or a core count below 1
- type names that are empty or contain a hyphen
- peaks or measurements that are not positive, finite numbers
- measurements without a peak, including each type in a combined group
- compute types with more than one measurement, or a measurement without a type used
  together with typed ones
"""
function validate_params(params::RooflineParams)
    problems = String[]
    has_peak(specs, name) = haskey(specs, name) && !isnothing(specs[name].peak)
    is_valid(value) = isfinite(value) && value > 0

    params.num_cores >= 1 || push!(problems, "number of cores must be at least 1")

    for (specs, kind) in ((params.memory_specs, "memory"), (params.compute_specs, "compute"))
        any(name -> has_peak(specs, name), keys(specs)) || push!(problems, "no $kind peak")
        for (name, spec) in specs
            if isempty(name) || contains(name, "-")
                push!(problems, "invalid $kind type name \"$name\" (empty or contains '-')")
            end
            for (label, value) in pairs(spec)
                if !isnothing(value) && !is_valid(value)
                    push!(problems, "$kind $label for $name must be positive, got $value")
                end
            end
            if !isnothing(spec.measured) && !has_peak(specs, name)
                push!(problems, "$kind measurement $name without a peak")
            end
        end
    end

    grouped = String[]
    for (types, value) in params.combined_flops_groups
        group = join(types, "+")
        isempty(types) && push!(problems, "combined measurement without any types")
        is_valid(value) || push!(problems, "combined measurement $group must be positive, got $value")
        for name in types
            if !has_peak(params.compute_specs, name)
                push!(problems, "combined measurement $group without a peak for $name")
            elseif !isnothing(params.compute_specs[name].measured)
                push!(problems, "$name has its own measurement and is in combined measurement $group")
            end
            name in grouped && push!(problems, "$name is in more than one combined measurement")
            push!(grouped, name)
        end
    end

    if !isnothing(params.combined_flops)
        is_valid(params.combined_flops) ||
            push!(problems, "combined measurement must be positive, got $(params.combined_flops)")
        if !isempty(grouped) || any(spec -> !isnothing(spec.measured), values(params.compute_specs))
            push!(problems, "a measurement without a type cannot be used with typed measurements")
        end
    end

    isempty(problems) || error("Invalid roofline setup:\n  " * join(sort!(problems), "\n  "))
    return
end

# Turn combined measurements of a single type into ordinary measurements of that type. Any that
# cannot be converted (no peak, or already measured) are kept for validate_params to report.
function convert_single_type_groups(params::RooflineParams)
    compute_specs = copy(params.compute_specs)
    groups = empty(params.combined_flops_groups)
    for (types, value) in params.combined_flops_groups
        spec = length(types) == 1 ? get(compute_specs, only(types), nothing) : nothing
        if isnothing(spec) || isnothing(spec.peak) || !isnothing(spec.measured)
            push!(groups, (types, value))
        else
            name = only(types)
            @warn "Combined measurement has only one type. Using it as the measurement for $name."
            compute_specs[name] = (peak = spec.peak, measured = value)
        end
    end
    return RooflineParams(
        params.memory_specs, compute_specs, params.combined_flops, groups,
        params.num_cores, params.topology, params.cpu_name, params.app_name,
    )
end

"""
    params_to_config(params::RooflineParams, output_opts::OutputOptions=OutputOptions()) -> RooflineConfig

Convert user parameters to internal configuration for plotting and reporting.

Processes memory/compute specs, creates measurements, assigns colors, and determines
display mode (simple vs hierarchical). Fully generic - supports any type names.
"""
function params_to_config(params::RooflineParams, output_opts::OutputOptions)
    compute_roofs = ComputeRoof[]
    memory_levels = MemoryLevel[]
    measurements = Measurement[]

    params = convert_single_type_groups(params)
    validate_params(params)

    # Build all memory levels from generic specifications
    # A peak without a measurement still draws its bandwidth line
    for (type_name, spec) in params.memory_specs
        if !isnothing(spec.peak)
            # Color will be assigned after sorting
            push!(memory_levels, MemoryLevel(type_name, spec.peak, :black))
        end
    end

    # Sort memory levels by bandwidth (descending: fastest first, slowest last)
    sort!(memory_levels, by = m -> m.peak_bw, rev = true)

    # Assign colors from user palette (if provided) or default palette
    assign_colors!(
        memory_levels,
        output_opts.mem_colors,
        MEMORY_COLORS,
        (ml, color) -> MemoryLevel(ml.name, ml.peak_bw, color),
    )

    # Build compute roofs from generic specifications
    for (type_name, spec) in params.compute_specs
        if !isnothing(spec.peak)
            # Color will be assigned after sorting
            push!(compute_roofs, ComputeRoof(type_name, spec.peak, :black))
        end
    end

    # Sort compute roofs by performance (ascending: lowest first, highest last)
    sort!(compute_roofs, by = r -> r.peak_flops)

    # Assign colors from user palette (if provided) or default palette
    assign_colors!(
        compute_roofs,
        output_opts.compute_colors,
        COMPUTE_COLORS,
        (roof, color) -> ComputeRoof(roof.name, roof.peak_flops, color),
    )

    # Create measurements for the primary (slowest) memory level first, then the others
    slowest = lastindex(memory_levels)
    for i in Iterators.flatten((slowest, 1:(slowest - 1)))
        memory_level = memory_levels[i]
        measured_bw = params.memory_specs[memory_level.name].measured
        isnothing(measured_bw) && continue
        for roof in compute_roofs
            roof_measured = get_measured_flops(params, roof.name)
            if !isnothing(roof_measured)
                push!(
                    measurements,
                    Measurement(roof.name, memory_level.name, roof_measured, measured_bw),
                )
            end
        end
    end

    # A point needs both values, so one without the other cannot be drawn
    has_bandwidth = any(m -> !isnothing(params.memory_specs[m.name].measured), memory_levels)
    has_flops = any(r -> !isnothing(get_measured_flops(params, r.name)), compute_roofs)
    if has_bandwidth != has_flops
        missing_value = has_bandwidth ? "FLOPs" : "bandwidth"
        @warn "No measurements will be shown: there is no measured $missing_value."
    end

    # Build combined compute groups from combined measurements
    # Groups track which compute types share the same measured value
    combined_compute_groups = Vector{Vector{String}}()

    # Add groups from explicit combined_flops_groups parameter
    for (types, _) in params.combined_flops_groups
        push!(combined_compute_groups, types)
    end

    # A measurement without a type covers every compute type
    if !isnothing(params.combined_flops) && length(compute_roofs) > 1
        push!(combined_compute_groups, [roof.name for roof in compute_roofs])
    end

    # Determine plotting mode: simple (linear) or hierarchical (log-log)
    simple_mode = output_opts.force_simple || length(memory_levels) == 1

    return RooflineConfig(
        compute_roofs,
        memory_levels,
        measurements,
        combined_compute_groups,
        params.num_cores,
        params.topology,
        params.cpu_name,
        params.app_name,
        simple_mode,
        output_opts.table_format,
    )
end

# Convenience overload with default OutputOptions
function params_to_config(params::RooflineParams)
    return params_to_config(params, OutputOptions())
end

"""
    generate_output_filename(params::RooflineParams, hierarchical::Bool, format::String="png") -> String

Generate output filename based on CPU, topology, plot type, and format.
"""
function generate_output_filename(
        params::RooflineParams,
        hierarchical::Bool,
        format::String = "png",
    )
    topo_clean = replace(lowercase(params.topology), " " => "_")
    cpu_clean = replace(params.cpu_name, " " => "_", "-" => "_")
    prefix = hierarchical ? "roofline_hierarchical" : "roofline"

    # Include cores in filename only if specified (not default value of 1)
    cores_str = params.num_cores > 1 ? "_$(params.num_cores)cores" : ""

    return "$(prefix)_$(cpu_clean)$(cores_str)_$(topo_clean).$(format)"
end
