#!/bin/bash

# Usage: step3_skullstrp_reg.sh <asl_dir> <m0_dir>
asl_dir="$1"
m0_dir="$2"

# Define file paths
asl_pattern="_hasl.nii.gz"
m0_file="${m0_dir}/m0_calibration.nii.gz"
asl_output_dir="$asl_dir"

# Output file paths
asl_reg_file="${asl_output_dir}/hasl_registered.nii.gz"
m0_strpd_file="${m0_dir}/m0_calibration_strpd.nii.gz"
mask_file="${m0_dir}/mask.nii.gz"

# Check if the M0 file exists
if [[ ! -f "$m0_file" ]]; then
    echo "Error: M0 file '$m0_file' does not exist."
    exit 1
fi

# Find the ASL file in the asl directory
asl_file=$(find "$asl_dir" -name "*$asl_pattern" | head -n 1)
if [[ -z "$asl_file" ]]; then
    echo "Error: No ASL file ending with '$asl_pattern' found in '$asl_dir'."
    exit 1
elif [[ $(find "$asl_dir" -name "*$asl_pattern" | wc -l) -gt 1 ]]; then
    echo "Error: More than one ASL file ending with '$asl_pattern' found in '$asl_dir'."
    exit 1
fi

echo "ASL file found: $asl_file"

# Perform motion correction using mcflirt
echo "Running motion correction on $asl_file..."
mcflirt -in "$asl_file" -o "$asl_reg_file" -refvol "$m0_file"

# Check if the registered ASL file was created
if [[ ! -f "$asl_reg_file" ]]; then
    echo "Error: Motion correction failed. Registered file '$asl_reg_file' was not created."
    exit 1
fi
echo "Motion correction completed. Registered ASL file: $asl_reg_file"

# Perform skull stripping on the M0 file
#echo "Running skull stripping on $m0_file..."
${FREESURFER_HOME}/bin/mri_synthstrip -i "$m0_file" -o "$m0_strpd_file" -m "$mask_file"

# Check if the skull-stripped files were created
if [[ -f "$m0_strpd_file" && -f "$mask_file" ]]; then
    echo "Skull stripping completed successfully."
    echo "Stripped M0 file: $m0_strpd_file"
    echo "Mask file: $mask_file"
else
    echo "Error: Skull stripping failed. Output files were not created."
    exit 1
fi

