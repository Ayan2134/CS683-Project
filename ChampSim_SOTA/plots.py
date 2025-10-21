import os
import re
import matplotlib.pyplot as plt
import numpy as np

# --- Configuration ---
# Directory where the simulation result files are stored
results_dir = "results"
# Directory where the trace files are located
trace_dir = "trace_files"
# List of replacement policies to plot
policies = ["lru", "srrip", "pacipv"]
# --- End Configuration ---

# Automatically find trace files
try:
    trace_files = [f for f in os.listdir(trace_dir) if f.endswith(".trace.gz")]
    traces = sorted([os.path.splitext(os.path.splitext(f)[0])[0] for f in trace_files])
except FileNotFoundError:
    print(f"Error: Trace directory '{trace_dir}' not found. Please check the path.")
    traces = []

# Data storage dictionaries
ipc_data = {policy: {} for policy in policies}
mpki_data = {policy: {} for policy in policies} # For total MPKI (optional)
mpki_breakdown = {policy: {} for policy in policies} # For demand/prefetch MPKI

# Regex patterns to extract data from the output files
ipc_pattern = re.compile(r"CPU 0 cumulative IPC:\s*([0-9.]+)\s*instructions:\s*([0-9]+)")
llc_load_miss_pattern = re.compile(r"LLC LOAD\s+ACCESS:\s+\d+\s+HIT:\s+\d+\s+MISS:\s+(\d+)")
llc_rfo_miss_pattern = re.compile(r"LLC RFO\s+ACCESS:\s+\d+\s+HIT:\s+\d+\s+MISS:\s+(\d+)")
llc_prefetch_miss_pattern = re.compile(r"LLC PREFETCH\s+ACCESS:\s+\d+\s+HIT:\s+\d+\s+MISS:\s+(\d+)")
llc_translation_miss_pattern = re.compile(r"LLC TRANSLATION\s+ACCESS:\s+\d+\s+HIT:\s+\d+\s+MISS:\s+(\d+)")

# --- Data Parsing ---
for policy in policies:
    for trace in traces:
        filename = os.path.join(results_dir, policy, f"{trace}_{policy}.txt")
        if not os.path.exists(filename):
            print(f"Warning: File not found, skipping: {filename}")
            continue

        try:
            with open(filename, "r") as f:
                content = f.read()

                # Extract IPC and Instructions
                ipc_match = ipc_pattern.search(content)
                ipc = float(ipc_match.group(1)) if ipc_match else 0
                instructions = int(ipc_match.group(2)) if ipc_match else 0
                ipc_data[policy][trace] = ipc

                # Extract LLC Miss components
                load_misses = int(llc_load_miss_pattern.search(content).group(1))
                rfo_misses = int(llc_rfo_miss_pattern.search(content).group(1))
                prefetch_misses = int(llc_prefetch_miss_pattern.search(content).group(1))
                translation_misses = int(llc_translation_miss_pattern.search(content).group(1))

                # Demand misses are from CPU loads, RFOs (writes), and translations
                demand_misses = load_misses + rfo_misses + translation_misses
                total_misses = demand_misses + prefetch_misses

                # Calculate MPKI (Misses Per Kilo Instruction)
                if instructions > 0:
                    demand_mpki = (demand_misses / (instructions / 1000.0))
                    prefetch_mpki = (prefetch_misses / (instructions / 1000.0))
                    total_mpki = (total_misses / (instructions / 1000.0))
                else:
                    demand_mpki, prefetch_mpki, total_mpki = 0, 0, 0

                mpki_breakdown[policy][trace] = {'demand': demand_mpki, 'prefetch': prefetch_mpki}
                mpki_data[policy][trace] = total_mpki

        except (AttributeError, ValueError, IndexError) as e:
            print(f"Error parsing file {filename}: {e}")
            mpki_breakdown[policy][trace] = {'demand': 0, 'prefetch': 0}
            mpki_data[policy][trace] = 0
            ipc_data[policy][trace] = 0
        except Exception as e:
            print(f"An unexpected error occurred with file {filename}: {e}")


# --- Plotting ---
if traces: # Only plot if traces were found
    num_traces = len(traces)
    x = np.arange(len(policies))
    bar_width = 0.8 / num_traces if num_traces > 0 else 0.8

    # 1. Stacked Bar Chart for MPKI Breakdown
    fig_mpki, ax_mpki = plt.subplots(figsize=(12, 7))
    colors = plt.cm.get_cmap('tab10', num_traces)

    for i, trace in enumerate(traces):
        demand_vals = [mpki_breakdown[p].get(trace, {}).get('demand', 0) for p in policies]
        prefetch_vals = [mpki_breakdown[p].get(trace, {}).get('prefetch', 0) for p in policies]
        
        pos = x - (bar_width * num_traces / 2) + (i * bar_width) + bar_width / 2

        # Plot demand bars (bottom)
        ax_mpki.bar(pos, demand_vals, bar_width, label=f'{trace} (Demand)', color=colors(i), edgecolor='black')
        # Plot prefetch bars (stacked on top)
        ax_mpki.bar(pos, prefetch_vals, bar_width, bottom=demand_vals, label=f'{trace} (Prefetch)', color=colors(i), hatch='//', edgecolor='black')

    ax_mpki.set_ylabel('LLC MPKI (Misses Per Kilo-Instruction)', fontsize=12)
    ax_mpki.set_title('LLC MPKI Breakdown: Demand vs. Prefetch', fontsize=14)
    ax_mpki.set_xticks(x)
    ax_mpki.set_xticklabels([p.upper() for p in policies], rotation=45, ha="right")
    ax_mpki.grid(axis='y', linestyle='--', alpha=0.7)
    
    # Custom legend to avoid duplicates
    from matplotlib.patches import Patch
    legend_elements = [
        Patch(facecolor='gray', edgecolor='black', label='Demand Misses'),
        Patch(facecolor='gray', edgecolor='black', hatch='//', label='Prefetch Misses')
    ]
    ax_mpki.legend(handles=legend_elements, title='Miss Type', bbox_to_anchor=(1.05, 1), loc='upper left')

    fig_mpki.tight_layout()
    plt.savefig("mpki_breakdown_comparison.png", bbox_inches='tight')
    print("Generated MPKI breakdown plot: mpki_breakdown_comparison.png")

    # 2. Bar Chart for Speedup
    speedup_data = {p: {} for p in policies}
    for trace in traces:
        lru_ipc = ipc_data["lru"].get(trace, 0)
        if lru_ipc > 0:
            for policy in policies:
                speedup_data[policy][trace] = ipc_data[policy].get(trace, 0) / lru_ipc
        else:
            for policy in policies:
                speedup_data[policy][trace] = 0 # Avoid division by zero

    fig_speedup, ax_speedup = plt.subplots(figsize=(12, 7))

    for i, trace in enumerate(traces):
        speedup_vals = [speedup_data[p].get(trace, 0) for p in policies]
        pos = x - (bar_width * num_traces / 2) + (i * bar_width) + bar_width / 2
        ax_speedup.bar(pos, speedup_vals, bar_width, label=trace, color=colors(i), edgecolor='black')

    ax_speedup.axhline(y=1.0, color='r', linestyle='--', linewidth=1.5, label='Baseline (LRU)')
    ax_speedup.set_ylabel('Speedup (Normalized to LRU)', fontsize=12)
    ax_speedup.set_title('Performance Speedup Relative to LRU', fontsize=14)
    ax_speedup.set_xticks(x)
    ax_speedup.set_xticklabels([p.upper() for p in policies], rotation=45, ha="right")
    ax_speedup.grid(axis='y', linestyle='--', alpha=0.7)
    ax_speedup.legend(title='Trace File', bbox_to_anchor=(1.05, 1), loc='upper left')

    fig_speedup.tight_layout()
    plt.savefig("speedup_comparison.png", bbox_inches='tight')
    print("Generated speedup plot: speedup_comparison.png")

    plt.show()
else:
    print("No trace files found. Skipping plot generation.")