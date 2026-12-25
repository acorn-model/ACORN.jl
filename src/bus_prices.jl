# The price at each bus from the shadow prices of a run's limits. bus_lmps (zonal_results.jl) uses bus_prices while the
# run's System is in memory, and nodal_prices (queries/nodal_prices.jl) from a results folder.

"""
    merged_branch_row(row, name, branch_names)

The PTDF row (one entry per bus) of the flow that a FlowRateConstraint dual is named after, with `row(branch)` a
branch's PTDF row. The flow is a branch's, or that of PowerNetworkMatrices' merged parallel circuits
"<name>double_circuit", which is the sum of its circuits' flows.
"""
function merged_branch_row(row, name, branch_names)
    endswith(name, "double_circuit") || return row(name)
    stem = chopsuffix(name, "double_circuit")
    circuits = [b for b in branch_names if b == stem || startswith(b, stem * "~")]
    isempty(circuits) && error("no branches for the merged parallel circuits $(name)")
    return foldl((a, b) -> a .+ b, row.(circuits))
end

"""
    bus_prices(read, lambda, times, buses, base_power; branch_row, interface_row, tie_row)

Each bus's price in each of `times` (hours x `buses`), in \\\$/MWh:

    (lambda + sum_l PTDF_lb (mu_ub_l + mu_lb_l) + sum_i (sum_(l in i) d_il PTDF_lb) (nu_ub_i + nu_lb_i)
     - sum_g (sum_(l in g) d_gl PTDF_lb) eta_g) / base_power

where l is a branch, i an interface and g a neighbor with its border branches. `lambda` has an entry per hour, the dual
of CopperPlateBalanceConstraint; mu is the dual of FlowRateConstraint, nu of InterfaceFlowLimit and eta of
TieNetFlowConstraint (with `tie_hurdle`). `d_il` is the direction of branch l in interface i, and `d_gl` that of border
branch l into New York. `read(key)` gives a table of duals in long form (DateTime, name, value), or nothing.
`branch_row(name)`, `interface_row(name)` and `tie_row(name)` give the row, over the buses, that multiplies a dual: the
change in the constrained flow with 1 MW injected at each bus. docs/design/outputs.md derives the formula and its signs.
"""
function bus_prices(read, lambda, times, buses, base_power; branch_row, interface_row, tie_row)
    pos = Dict(t => i for (i, t) in enumerate(times))
    lmp = repeat(lambda, 1, length(buses))
    for (key, row_of) in (("FlowRateConstraint__Line__ub", branch_row), ("FlowRateConstraint__Line__lb", branch_row),
                          ("FlowRateConstraint__Transformer2W__ub", branch_row),
                          ("FlowRateConstraint__Transformer2W__lb", branch_row),
                          ("InterfaceFlowLimit__TransmissionInterface__ub", interface_row),
                          ("InterfaceFlowLimit__TransmissionInterface__lb", interface_row),
                          ("TieNetFlowConstraint__Area", tie_row))
        df = read(key)
        df === nothing && continue
        # each constraint's duals over the hours, times the row of the flow it limits
        for g in groupby(df, :name)
            mu = zeros(length(times))
            for (t, v) in zip(g.DateTime, g.value)
                mu[pos[t]] += v
            end
            any(!iszero, mu) && (lmp .+= mu * transpose(row_of(first(g.name))))
        end
    end
    return lmp ./ base_power
end
