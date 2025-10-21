#!/bin/bash

################################################################################
# ChampSim Experiment Runner
# This script builds and runs ChampSim with different replacement policies
# on multiple traces and organizes the results
################################################################################

set -e  # Exit on error

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Configuration
TRACE_DIR="trace_files"
RESULTS_DIR="results"
WARMUP_INSTRUCTIONS=25000000
SIMULATION_INSTRUCTIONS=50000000

# Replacement policies and their configurations
declare -A CONFIGS
CONFIGS["lru"]="AlderLake-LRU.json"
CONFIGS["srrip"]="AlderLake-SRRIP.json"
CONFIGS["drrip"]="AlderLake-DRRIP.json"
CONFIGS["pacipv"]="AlderLake-PACIPV.json"

declare -A EXECUTABLES
EXECUTABLES["lru"]="bin/champsim-alderlake-lru"
EXECUTABLES["srrip"]="bin/champsim-alderlake-srrip"
EXECUTABLES["drrip"]="bin/champsim-alderlake-drrip"
EXECUTABLES["pacipv"]="bin/champsim-pacipv"

# IPV configuration for PACIPV
# Using GAPs-optimized IPV values (adjusted for ChampSim constraints: all values must be >= 1)
# Original research values [0,0,0,1,3], [0,0,1,1,3] shifted by +1 to meet constraints
LLC_IPV_VALUE="1,1,1,2,4#1,1,2,2,4"

################################################################################
# Helper Functions
################################################################################

print_header() {
    echo -e "${BLUE}================================================${NC}"
    echo -e "${BLUE}$1${NC}"
    echo -e "${BLUE}================================================${NC}"
}

print_success() {
    echo -e "${GREEN}✓ $1${NC}"
}

print_error() {
    echo -e "${RED}✗ $1${NC}"
}

print_info() {
    echo -e "${YELLOW}➜ $1${NC}"
}

################################################################################
# Main Functions
################################################################################

# Create results directory structure
create_results_dirs() {
    print_header "Creating Results Directory Structure"
    
    mkdir -p "$RESULTS_DIR"
    
    for policy in "${!CONFIGS[@]}"; do
        mkdir -p "$RESULTS_DIR/$policy"
        print_success "Created $RESULTS_DIR/$policy"
    done
    
    echo ""
}

# Build all configurations
build_configs() {
    print_header "Building ChampSim Configurations"
    
    for policy in "${!CONFIGS[@]}"; do
        config_file="${CONFIGS[$policy]}"
        
        print_info "Building configuration: $policy ($config_file)"
        
        if [ ! -f "$config_file" ]; then
            print_error "Configuration file $config_file not found!"
            exit 1
        fi
        
        # Run config script
        ./config.sh "$config_file"
        
        # Build
        make -j$(nproc)
        
        # Check if executable was created
        if [ -f "${EXECUTABLES[$policy]}" ]; then
            print_success "Built ${EXECUTABLES[$policy]}"
        else
            print_error "Failed to build ${EXECUTABLES[$policy]}"
            exit 1
        fi
        
        echo ""
    done
}

# Run experiments for a single policy
run_policy_experiments() {
    local policy=$1
    local executable="${EXECUTABLES[$policy]}"
    
    print_header "Running Experiments for $policy"
    
    if [ ! -f "$executable" ]; then
        print_error "Executable $executable not found!"
        return 1
    fi
    
    # Get list of traces
    local traces=($(ls "$TRACE_DIR"/*.trace.gz 2>/dev/null))
    
    if [ ${#traces[@]} -eq 0 ]; then
        print_error "No traces found in $TRACE_DIR"
        return 1
    fi
    
    print_info "Found ${#traces[@]} traces to process"
    echo ""
    
    # Run each trace
    local trace_num=0
    for trace_path in "${traces[@]}"; do
        trace_num=$((trace_num + 1))
        trace_name=$(basename "$trace_path" .trace.gz)
        
        print_info "[$trace_num/${#traces[@]}] Running trace: $trace_name"
        
        # Output file
        output_file="$RESULTS_DIR/$policy/${trace_name}_${policy}.txt"
        
        # Run simulation
        if [ "$policy" == "pacipv" ]; then
            # PACIPV needs LLC_IPV environment variable
            LLC_IPV="$LLC_IPV_VALUE" "$executable" \
                --warmup-instructions $WARMUP_INSTRUCTIONS \
                --simulation-instructions $SIMULATION_INSTRUCTIONS \
                "$trace_path" 2>&1 | grep -v "WARNING: physical memory size" > "$output_file"
        else
            # Other policies run normally
            "$executable" \
                --warmup-instructions $WARMUP_INSTRUCTIONS \
                --simulation-instructions $SIMULATION_INSTRUCTIONS \
                "$trace_path" 2>&1 | grep -v "WARNING: physical memory size" > "$output_file"
        fi
        
        if [ $? -eq 0 ]; then
            print_success "Completed: $trace_name → $output_file"
        else
            print_error "Failed: $trace_name (check $output_file for errors)"
        fi
        
        echo ""
    done
}

# Run all experiments
run_all_experiments() {
    print_header "Running All Experiments"
    
    for policy in "${!CONFIGS[@]}"; do
        run_policy_experiments "$policy"
    done
}

# Generate summary report
generate_summary() {
    print_header "Generating Summary Report"
    
    summary_file="$RESULTS_DIR/summary.txt"
    
    echo "ChampSim Experiment Results Summary" > "$summary_file"
    echo "Generated: $(date)" >> "$summary_file"
    echo "======================================" >> "$summary_file"
    echo "" >> "$summary_file"
    
    echo "Configuration:" >> "$summary_file"
    echo "  Warmup Instructions: $WARMUP_INSTRUCTIONS" >> "$summary_file"
    echo "  Simulation Instructions: $SIMULATION_INSTRUCTIONS" >> "$summary_file"
    echo "" >> "$summary_file"
    
    # Extract IPC for each policy and trace
    echo "IPC Results:" >> "$summary_file"
    echo "============" >> "$summary_file"
    printf "%-40s" "Trace" >> "$summary_file"
    for policy in lru srrip drrip pacipv; do
        printf "%-12s" "$policy" >> "$summary_file"
    done
    echo "" >> "$summary_file"
    echo "--------------------------------------------------------------------------------" >> "$summary_file"
    
    # Get list of traces
    local traces=($(ls "$TRACE_DIR"/*.trace.gz 2>/dev/null))
    
    for trace_path in "${traces[@]}"; do
        trace_name=$(basename "$trace_path" .trace.gz)
        printf "%-40s" "$trace_name" >> "$summary_file"
        
        for policy in lru srrip drrip pacipv; do
            result_file="$RESULTS_DIR/$policy/${trace_name}_${policy}.txt"
            
            if [ -f "$result_file" ]; then
                # Extract IPC value (looking for "cumulative IPC: X.XXX")
                ipc=$(grep "cumulative IPC:" "$result_file" | tail -1 | awk '{print $4}')
                if [ -n "$ipc" ]; then
                    printf "%-12s" "$ipc" >> "$summary_file"
                else
                    printf "%-12s" "ERROR" >> "$summary_file"
                fi
            else
                printf "%-12s" "N/A" >> "$summary_file"
            fi
        done
        echo "" >> "$summary_file"
    done
    
    echo "" >> "$summary_file"
    echo "Detailed results are available in the $RESULTS_DIR directory" >> "$summary_file"
    
    print_success "Summary report generated: $summary_file"
    echo ""
    
    # Display summary on screen
    cat "$summary_file"
}

# Clean build artifacts
clean_build() {
    print_header "Cleaning Build Artifacts"
    
    print_info "Running make clean..."
    make clean 2>/dev/null || true
    
    print_info "Removing executables..."
    for policy in "${!EXECUTABLES[@]}"; do
        if [ -f "${EXECUTABLES[$policy]}" ]; then
            rm -f "${EXECUTABLES[$policy]}"
            print_success "Removed ${EXECUTABLES[$policy]}"
        fi
    done
    
    echo ""
}

# Display usage
show_usage() {
    cat << EOF
Usage: $0 [OPTION]

Options:
    all             Build and run all experiments (default)
    build           Only build all configurations
    run             Only run experiments (assumes already built)
    clean           Clean build artifacts
    summary         Generate summary report only
    help            Show this help message

Example:
    $0 all          # Build and run everything
    $0 build        # Just build
    $0 run          # Just run experiments
    $0 clean        # Clean everything
    
Configuration files used:
EOF
    for policy in "${!CONFIGS[@]}"; do
        echo "  - $policy: ${CONFIGS[$policy]}"
    done
}

################################################################################
# Main Script
################################################################################

main() {
    local action="${1:-all}"
    
    case "$action" in
        build)
            create_results_dirs
            build_configs
            print_success "Build complete!"
            ;;
        run)
            create_results_dirs
            run_all_experiments
            generate_summary
            print_success "All experiments complete!"
            ;;
        all)
            create_results_dirs
            build_configs
            run_all_experiments
            generate_summary
            print_success "All tasks complete!"
            ;;
        clean)
            clean_build
            print_success "Clean complete!"
            ;;
        summary)
            generate_summary
            ;;
        help|--help|-h)
            show_usage
            ;;
        *)
            print_error "Unknown option: $action"
            echo ""
            show_usage
            exit 1
            ;;
    esac
}

# Run main function
main "$@"
