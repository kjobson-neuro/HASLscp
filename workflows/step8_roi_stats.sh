#!/bin/bash

# Usage: step8_roi_stats.sh <map_file> <label> <work_dir> <m0_dir> <std_dir> <stats_dir>
# Extracts ROI statistics from one parameter map (e.g. label "cbf" or "att")
# for each atlas warped into subject space by step7
map_file="$1"
label="$2"
work_dir="$3"
m0_dir="$4"
std_dir="$5"
stats_dir="$6"

# ROI atlases for statistical analysis
roi_list=("arterial2" "cortical" "subcortical" "thalamus" "landau" "schaefer2018")

map_mas="${work_dir}/${label}_mas.nii.gz"

# Decimal places for mean and standard deviation (ATT uses 2)
decimals=1
[ "$label" = "att" ] && decimals=2

process_roi() {
    local roi="$1"
    echo "Processing ROI: ${roi} (${label})"

    fslmaths "${work_dir}/w_${roi}.nii.gz" -mas "${m0_dir}/mask_ero.nii.gz" "${work_dir}/w_${roi}_mas.nii.gz"
    fslstats -K "${work_dir}/w_${roi}_mas.nii.gz" "$map_mas" -M -S > "${stats_dir}/tmp_${label}_${roi}.txt"
    fslstats -K "${work_dir}/w_${roi}_mas.nii.gz" "$map_mas" -V > "${stats_dir}/${label}_${roi}_vox.txt"
    paste "${std_dir}/${roi}_label.txt" -d ' ' "${stats_dir}/tmp_${label}_${roi}.txt" "${stats_dir}/${label}_${roi}_vox.txt" > "${stats_dir}/${label}_${roi}.txt"
}

format_roi_stats() {
    local roi="$1"
    local input_file="${stats_dir}/${label}_${roi}.txt"
    local output_file="${stats_dir}/formatted_${label}_${roi}.txt"
    local temp_dir="${work_dir}/temp_$(date +%s)"
    mkdir -p "$temp_dir"

    local temp_file="$temp_dir/tmp_${label}_${roi}.txt"
    echo "Region | Mean ${label^^} | Standard Deviation | Voxels | Volume" > "$temp_file"

    while IFS= read -r line; do
        [[ -z "$line" ]] && continue

        local mean_val std_dev voxels volume region
        mean_val=$(echo "$line" | awk '{print $(NF-3)}')
        std_dev=$(echo "$line" | awk '{print $(NF-2)}')
        voxels=$(echo "$line" | awk '{print $(NF-1)}')
        volume=$(echo "$line" | awk '{print $NF}')

        region=$(echo "$line" | awk '{
            for (i=1; i<=NF-4; i++)
            printf "%s ", $i;
        }' | sed 's/[[:space:]]$//')

        # Skip lines with 'missing label' or bad entries
        [[ -z "$region" || "$region" == "0" || "$region" == *"missing label"* ]] && continue
        (( voxels < 10 )) && continue

        formatted_mean=$(printf "%.${decimals}f" "$mean_val")
        formatted_std=$(printf "%.${decimals}f" "$std_dev")
        formatted_voxels=$(printf "%.1f" "$voxels")
        formatted_volume=$(printf "%.1f" "$volume")

        echo "$region | $formatted_mean | $formatted_std | $formatted_voxels | $formatted_volume" >> "$temp_file"
    done < "$input_file"

    column -t -s '|' -o '|' "$temp_file" > "$output_file"
    rm -rf "$temp_dir"
}

# Mask the map with the eroded mask
fslmaths "$map_file" -mas "${m0_dir}/mask_ero.nii.gz" "$map_mas"

for roi in "${roi_list[@]}"; do
    process_roi "$roi"
done

for roi in "${roi_list[@]}"; do
    format_roi_stats "$roi"
done
