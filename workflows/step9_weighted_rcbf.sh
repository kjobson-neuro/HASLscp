#!/bin/bash

# Usage: step9_weighted_rcbf.sh <stats_dir>
# Extracts AD-related regions and calculates weighted CBF/rCBF from the
# formatted_cbf_<roi>.txt tables written by step8
stats_dir="$1"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"
}

# Target regions for AD-related analysis
target_regions=(
    "Left_Hippocampus"
    "Right_Hippocampus"
    "Left_Putamen"
    "Right_Putamen"
    "Cingulate_Gyrus,_posterior_division"
    "Precuneous_Cortex"
)

# ==============================================================================
# EXTRACT AD-RELATED REGIONS
# ==============================================================================

extract_ad_regions() {
    log "Extracting AD-related regions"

    local extracted_file="${stats_dir}/extracted_regions_combined.txt"
    echo "Region | Mean CBF | Standard Deviation | Voxels | Volume" > "$extracted_file"

    for type in cortical subcortical landau; do
        local source_file="${stats_dir}/formatted_cbf_${type}.txt"
        [[ -f "$source_file" ]] || continue

        while IFS= read -r line; do
            [[ "$line" == "Region |"* ]] || [[ -z "$line" ]] && continue

            local region
            region=$(echo "$line" | awk -F '|' '{print $1}' | xargs)

            for target in "${target_regions[@]}"; do
                if [[ "$region" == "$target" ]]; then
                    echo "$line" >> "$extracted_file"
                fi
            done
        done < "$source_file"
    done
}

# ==============================================================================
# WEIGHTED rCBF CALCULATIONS
# ==============================================================================

calculate_weighted_rcbf() {
    log "Calculating weighted rCBF values"

    local cortical="${stats_dir}/formatted_cbf_cortical.txt"
    local subcortical="${stats_dir}/formatted_cbf_subcortical.txt"
    local landau="${stats_dir}/formatted_cbf_landau.txt"

    pcc=$(grep "Cingulate_Gyrus,_posterior_division" "$cortical" | awk -F '|' '{print $2}' | xargs)
    pcc_voxel=$(grep "Cingulate_Gyrus,_posterior_division" "$cortical" | awk -F '|' '{print $5}' | xargs)
    precuneus=$(grep "Precuneous_Cortex" "$cortical" | awk -F '|' '{print $2}' | xargs)
    precuneus_voxel=$(grep "Precuneous_Cortex" "$cortical" | awk -F '|' '{print $5}' | xargs)
    hipp_left=$(grep "Left_Hippocampus" "$subcortical" | awk -F '|' '{print $2}' | xargs)
    hipp_left_voxel=$(grep "Left_Hippocampus" "$subcortical" | awk -F '|' '{print $5}' | xargs)
    hipp_right=$(grep "Right_Hippocampus" "$subcortical" | awk -F '|' '{print $2}' | xargs)
    hipp_right_voxel=$(grep "Right_Hippocampus" "$subcortical" | awk -F '|' '{print $5}' | xargs)
    grey_left=$(grep "Left_Cerebral_Cortex" "$subcortical" | awk -F '|' '{print $2}' | xargs)
    grey_left_vox=$(grep "Left_Cerebral_Cortex" "$subcortical" | awk -F '|' '{print $5}' | xargs)
    grey_right=$(grep "Right_Cerebral_Cortex" "$subcortical" | awk -F '|' '{print $2}' | xargs)
    grey_right_vox=$(grep "Right_Cerebral_Cortex" "$subcortical" | awk -F '|' '{print $5}' | xargs)
    white_left=$(grep "Left_Cerebral_White_Matter" "$subcortical" | awk -F '|' '{print $2}' | xargs)
    white_left_vox=$(grep "Left_Cerebral_White_Matter" "$subcortical" | awk -F '|' '{print $5}' | xargs)
    white_right=$(grep "Right_Cerebral_White_Matter" "$subcortical" | awk -F '|' '{print $2}' | xargs)
    white_right_vox=$(grep "Right_Cerebral_White_Matter" "$subcortical" | awk -F '|' '{print $5}' | xargs)
    putamen_left=$(grep "Left_Putamen" "$subcortical" | awk -F '|' '{print $2}' | xargs)
    putamen_left_vox=$(grep "Left_Putamen" "$subcortical" | awk -F '|' '{print $5}' | xargs)
    putamen_right=$(grep "Right_Putamen" "$subcortical" | awk -F '|' '{print $2}' | xargs)
    putamen_right_vox=$(grep "Right_Putamen" "$subcortical" | awk -F '|' '{print $5}' | xargs)
    landau_meta=$(grep "Landau_metaROI" "$landau" | awk -F '|' '{print $2}' | xargs)
    landau_meta_vox=$(grep "Landau_metaROI" "$landau" | awk -F '|' '{print $5}' | xargs)

    # Left and right grey matter
    grey_matter_weighted=$(echo "scale=4; ($grey_left * $grey_left_vox + $grey_right * $grey_right_vox) / ($grey_left_vox + $grey_right_vox)" | bc -l)

    # Left and right white matter
    white_matter_weighted=$(echo "scale=4; ($white_left * $white_left_vox + $white_right * $white_right_vox) / ($white_left_vox + $white_right_vox)" | bc -l)

    # Whole brain
    whole_brain_weighted=$(echo "scale=4; ($grey_left * $grey_left_vox + $grey_right * $grey_right_vox + $white_left * $white_left_vox + $white_right * $white_right_vox) / ($grey_left_vox + $grey_right_vox + $white_left_vox + $white_right_vox)" | bc -l)
    log "Whole brain weighted CBF: $whole_brain_weighted"

    # Left and right putamen
    putamen_weighted=$(echo "scale=4; ($putamen_left * $putamen_left_vox + $putamen_right * $putamen_right_vox) / ($putamen_left_vox + $putamen_right_vox)" | bc -l)

    # PCC+Precuneus calculation
    pcc_precuneus_weighted=$(echo "scale=4; ($pcc * $pcc_voxel + $precuneus * $precuneus_voxel) / ($pcc_voxel + $precuneus_voxel)" | bc -l)

    # Hippocampus calculation
    hippocampus_weighted=$(echo "scale=4; ($hipp_left * $hipp_left_voxel + $hipp_right * $hipp_right_voxel) / ($hipp_left_voxel + $hipp_right_voxel)" | bc -l)

    # Clear or create the output file
    local weighted_rcbf="${stats_dir}/weighted_rcbf.txt"
    : > "$weighted_rcbf"

    echo "Region | CBF | Voxels" > "$weighted_rcbf"

    # Whole brain
    if [[ -n "$whole_brain_weighted" && "$whole_brain_weighted" =~ ^[0-9.]+$ ]]; then
        whole_brain_vox=$(echo "scale=4; ($grey_left_vox + $grey_right_vox + $white_left_vox + $white_right_vox)" | bc -l)
        echo "Whole brain | $whole_brain_weighted | $whole_brain_vox" >> "$weighted_rcbf"
    else
        log "Whole brain CBF value is not a number"
    fi

    # Grey Matter
    if [[ -n "$grey_matter_weighted" && "$grey_matter_weighted" =~ ^[0-9.]+$ ]]; then
        grey_matter_vox=$(echo "$grey_right_vox + $grey_left_vox" | bc -l)
        echo "Grey_Matter L+R | $grey_matter_weighted | $grey_matter_vox" >> "$weighted_rcbf"
    else
        log "Grey_Matter_L+R value is not a number"
    fi

    # White Matter
    if [[ -n "$white_matter_weighted" && "$white_matter_weighted" =~ ^[0-9.]+$ ]]; then
        white_matter_vox=$(echo "$white_right_vox + $white_left_vox" | bc -l)
        echo "White_Matter L+R | $white_matter_weighted | $white_matter_vox" >> "$weighted_rcbf"
    else
        log "White_Matter_L+R value is not a number"
    fi

    # PCC+Precuneus row
    if [[ -n "$pcc_precuneus_weighted" && "$pcc_precuneus_weighted" =~ ^[0-9.]+$ ]]; then
        pcc_precuneus_vox=$(echo "$pcc_voxel + $precuneus_voxel" | bc -l)
        echo "PCC+Precuneus | $pcc_precuneus_weighted | $pcc_precuneus_vox" >> "$weighted_rcbf"
    else
        log "PCC+Precuneus value is not a number"
    fi

    # Hippocampus row
    if [[ -n "$hippocampus_weighted" && "$hippocampus_weighted" =~ ^[0-9.]+$ ]]; then
        hipp_vox=$(echo "$hipp_right_voxel + $hipp_left_voxel" | bc -l)
        echo "Hippocampus L+R | $hippocampus_weighted | $hipp_vox" >> "$weighted_rcbf"
    else
        log "Hippocampus_L+R value is not a number"
    fi

    cat "$weighted_rcbf"

    # Add ratio columns to extracted file
    local temp_file="${stats_dir}/temp_ratio_calc.txt"
    awk -F '|' -v put_cbf="$putamen_weighted" '
    BEGIN {
        OFS = " | "
        print "Region | Mean | rCBF | Voxels"
    }
    {
        if (NF < 3 || $0 ~ /^Region/) next

        mean = $2 + 0
        voxels = $3 + 0

        rCBF = (mean != 0 && put_cbf + 0 != 0) ? mean / put_cbf : "NA"

        printf "%s | %.0f | %.1f | %.0f\n", \
            $1, mean, rCBF, voxels
    }' "$weighted_rcbf" | column -t -s '|' -o '|' > "$temp_file"

    local weighted_table="${stats_dir}/weighted_table.txt"
    mv "$temp_file" "$weighted_table"
}

extract_ad_regions
calculate_weighted_rcbf
