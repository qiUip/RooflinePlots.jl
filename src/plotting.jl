"""
Plotting module for Roofline Model visualization.
"""

using Plots
using Printf

abstract type PlotAxes end
struct LinearAxes <: PlotAxes end
struct LogLogAxes <: PlotAxes end

plot_axes(config::RooflineConfig) = config.simple_mode ? LinearAxes() : LogLogAxes()

function axis_limits(axes::PlotAxes, top, bottom, fastest, slowest, measurements)
    ymin = min(bottom, isempty(measurements) ? bottom : minimum(m -> m.flops, measurements)) * 0.5
    ymax = top * 1.2
    ai_bounds = isempty(measurements) ? nothing : extrema(calculate_arithmetic_intensity, measurements)
    xmin, xmax = horizontal_limits(axes, top, bottom, fastest, slowest, ai_bounds)
    return xmin, xmax, ymin, ymax
end

horizontal_policy(::LinearAxes, top, bottom) =
    (;
    lower_roof = bottom, lower_factor = 0.2, upper_factor = 2.0,
    measured_factor = 1.5, floor = 0.5, min_span = 5.0,
)
horizontal_policy(::LogLogAxes, top, bottom) =
    (;
    lower_roof = top, lower_factor = 0.15, upper_factor = 5.0,
    measured_factor = 10.0, floor = 0.1, min_span = nothing,
)

function horizontal_limits(axes::PlotAxes, top, bottom, fastest, slowest, ai_bounds)
    policy = horizontal_policy(axes, top, bottom)
    xmin = policy.lower_roof / fastest * policy.lower_factor
    xmax = top / slowest * policy.upper_factor
    if !isnothing(ai_bounds)
        xmin = min(xmin, ai_bounds[1] * 0.5)
        xmax = max(xmax, ai_bounds[2] * policy.measured_factor)
    end
    xmin = max(policy.floor, xmin)
    if !isnothing(policy.min_span) && xmax - xmin < policy.min_span
        xmax = xmin + policy.min_span
    end
    return xmin, xmax
end

compute_label_position(::LinearAxes, roof, xmin, xmax, ymin, ymax) =
    (xmax - (xmax - xmin) * 0.03, roof.peak_flops + (ymax - ymin) * 0.02)
compute_label_position(::LogLogAxes, roof, xmin, xmax, ymin, ymax) =
    (xmax / (10^((log10(xmax) - log10(xmin)) * 0.03)), roof.peak_flops * 1.03)

function memory_label_position(::LinearAxes, memory, idx, top_roof, xmin, ymin)
    ridge_x = top_roof / memory.peak_bw
    label_x = xmin + (ridge_x - xmin) * 0.4
    return label_x, memory.peak_bw * label_x * 1.06
end

function memory_label_position(::LogLogAxes, memory, idx, top_roof, xmin, ymin)
    target_y = ymin * (1.8 - (idx - 1) * 0.25)
    label_x = target_y / memory.peak_bw
    if label_x >= xmin * 1.1
        return label_x, target_y * 1.06
    end
    label_x = xmin * 1.2
    return label_x, label_x * memory.peak_bw * 1.06
end

struct BandwidthLabelPosition
    x::Float64
    y::Float64
    bandwidth::Float64
end

function bandwidth_direction(sp::Plots.Subplot{Plots.GRBackend}, bandwidth)
    xmin, xmax = Plots.xlims(sp)
    x1, y1 = Plots.GR.wctondc(xmin, bandwidth * xmin)
    x2, y2 = Plots.GR.wctondc(xmax, bandwidth * xmax)
    return x2 - x1, y2 - y1
end

# GR's final viewport is available when resolving annotations.
function Plots.locate_annotation(
        sp::Plots.Subplot{Plots.GRBackend}, pos::Tuple{BandwidthLabelPosition}, label::Plots.PlotText,
    )
    position = only(pos)
    dx, dy = bandwidth_direction(sp, position.bandwidth)
    rotation = dx < 0 ? atand(-dy, -dx) : atand(dy, dx)
    return position.x, position.y, text(label, Plots.font(label.font; rotation))
end

memory_label(::LinearAxes, memory) = @sprintf("%s: %.1f GB/s", memory.name, memory.peak_bw)
memory_label(::LogLogAxes, memory) = @sprintf("%s: %.0f GB/s", memory.name, memory.peak_bw)

"""
    plot_roofline!(plt, config::RooflineConfig)

Add Roofline elements to an existing GR plot. The plot's axis scales are unchanged.
"""
function plot_roofline!(plt, config::RooflineConfig)
    if !(plt isa Union{Plots.Plot{Plots.GRBackend}, Plots.Subplot{Plots.GRBackend}})
        throw(ArgumentError("Roofline plots require GR. Call Plots.gr() before creating the destination plot."))
    end
    return draw_roofline!(plt, config, plot_axes(config))
end

function draw_roofline!(plt, config::RooflineConfig, axes::PlotAxes)
    bottom_roof, top_roof = extrema(r -> r.peak_flops, config.compute_roofs)
    slowest_memory, fastest_memory = extrema(m -> m.peak_bw, config.memory_levels)
    xmin, xmax, ymin, ymax = axis_limits(
        axes, top_roof, bottom_roof, fastest_memory, slowest_memory, config.measurements
    )

    # Draw memory bandwidth lines
    for memory in config.memory_levels
        x_end = top_roof / memory.peak_bw
        plot!(
            plt,
            [xmin, x_end],
            [xmin * memory.peak_bw, top_roof],
            label = "",
            color = memory.color,
            linewidth = 2.5,
        )
    end

    # Draw compute roofs (horizontal lines)
    for roof in config.compute_roofs
        x_start = roof.peak_flops / fastest_memory
        plot!(
            plt,
            [x_start, xmax],
            [roof.peak_flops, roof.peak_flops],
            label = "",
            color = roof.color,
            linewidth = 2.5,
        )
    end

    # Draw ridge point lines (vertical dashed lines)
    if config.show_ridges
        for roof in config.compute_roofs
            for memory in config.memory_levels
                ridge_ai = ridge_point(roof, memory)
                # Only draw if ridge point is within visible range
                if ridge_ai >= xmin && ridge_ai <= xmax
                    plot!(
                        plt,
                        [ridge_ai, ridge_ai],
                        [ymin, roof.peak_flops],
                        label = "",
                        color = memory.color,
                        linestyle = :dash,
                        linewidth = 1.5,
                        alpha = 0.6,
                    )
                end
            end
        end
    end

    # Draw measurement points
    # Track unique points to avoid plotting duplicates for combined measurements
    plotted_points = Set{Tuple{String, Float64, Float64}}()

    # Determine if we need compute-colored strokes
    # Count distinct compute groups (individual types or combined groups)
    distinct_compute_groups = Set{String}()
    for measurement in config.measurements
        # Find if this compute type is in a combined group
        combined_group = find_combined_group(config, measurement.compute_name)
        if !isnothing(combined_group)
            # Use sorted group as identifier to ensure consistency
            group_key = join(sort(combined_group), "+")
            push!(distinct_compute_groups, group_key)
        else
            # If not in a combined group, use the type itself
            push!(distinct_compute_groups, measurement.compute_name)
        end
    end
    use_compute_strokes = length(distinct_compute_groups) > 1

    for measurement in config.measurements
        ai = calculate_arithmetic_intensity(measurement)

        # Create unique key: (memory_name, ai, flops)
        # This ensures we only plot one point per unique measurement location
        point_key = (measurement.memory_name, ai, measurement.flops)

        # Skip if we've already plotted this exact point
        if point_key in plotted_points
            continue
        end
        push!(plotted_points, point_key)

        memory_level = find_memory_level(config, measurement.memory_name)
        compute_roof = find_compute_roof(config, measurement.compute_name)

        fill_color = memory_level.color
        stroke_color = use_compute_strokes ? compute_roof.color : fill_color

        label_text =
            use_compute_strokes ? "$(measurement.compute_name)/$(measurement.memory_name)" :
            measurement.memory_name

        scatter!(
            plt,
            [ai],
            [measurement.flops],
            label = "$(label_text) (AI=$(round(ai, digits = 1)))",
            markersize = 8,
            color = fill_color,
            markerstrokecolor = stroke_color,
            markerstrokewidth = 1,
        )
    end

    # Add labels for compute roofs
    for roof in config.compute_roofs
        x_pos, y_pos = compute_label_position(axes, roof, xmin, xmax, ymin, ymax)

        annotate!(
            plt,
            x_pos,
            y_pos,
            text(
                @sprintf("%s: %.0f GFLOP/s", roof.name, roof.peak_flops),
                10,
                roof.color,
                :bottom,
                :right,
            ),
        )
    end

    # Add labels for memory levels
    for (idx, memory) in enumerate(config.memory_levels)
        label_x, label_y = memory_label_position(axes, memory, idx, top_roof, xmin, ymin)
        annotate!(
            plt,
            (BandwidthLabelPosition(label_x, label_y, memory.peak_bw),),
            text(memory_label(axes, memory), 10, memory.color, :bottom, :left),
        )
    end

    # Set axis limits
    xlims!(plt, xmin, xmax)
    return ylims!(plt, ymin, ymax)
end

axes_style(::LinearAxes) = ("Roofline Analysis", :identity)
axes_style(::LogLogAxes) = ("Hierarchical Roofline", :log10)

"""
    plot(config::RooflineConfig; kwargs...)

Create a Roofline plot from a prepared configuration, using the GR backend.

Keywords override the default figure options: `xlabel`, `ylabel`, `title`, `legend`, `size`,
`dpi`, `grid`, `gridalpha`, `gridstyle`, `framestyle`, `titlefontsize`, `labelfontsize`,
`legendfontsize` and `margin`. Any other keyword throws an `ArgumentError`. Roofline
settings such as axis scales, colors and ridge lines belong in [`OutputOptions`](@ref).
"""
function Plots.plot(config::RooflineConfig; kwargs...)
    if !(Plots.backend() isa Plots.GRBackend)
        throw(ArgumentError("Roofline plots require GR. Call Plots.gr() before plotting."))
    end
    axes = plot_axes(config)
    title_type, scale = axes_style(axes)
    title_text = "$title_type: $(config.app_name)\n$(config.num_cores) cores, $(config.topology), $(config.cpu_name)"

    options = (;
        xlabel = "Arithmetic Intensity (FLOP/Byte)",
        ylabel = "Performance (GFLOP/s)",
        title = title_text,
        legend = :bottomright,
        size = (1000, 700),
        dpi = 300,
        grid = true,
        gridalpha = 0.2,
        gridstyle = :solid,
        framestyle = :box,
        titlefontsize = 13,
        labelfontsize = 12,
        legendfontsize = 9,
        margin = 5Plots.mm,
    )
    unsupported = setdiff(keys(kwargs), keys(options))
    if !isempty(unsupported)
        throw(
            ArgumentError(
                "Unsupported keyword(s) for plot(config): $(join(unsupported, ", ")). " *
                    "Supported: $(join(keys(options), ", ")).",
            ),
        )
    end

    plt = plot(; options..., kwargs..., xscale = scale, yscale = scale)
    draw_roofline!(plt, config, axes)

    return plt
end
