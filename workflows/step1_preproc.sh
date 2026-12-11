#!/bin/bash

# Usage: step1_preproc.sh <asl_zip> <m0_zip> <asl_dir> <m0_dir>
asl_zip="$1"
m0_zip="$2"
asl_dir="$3"
m0_dir="$4"

# Step 1: Unzip ASL zip file into a folder named 'asl_dcm'
mkdir -p "${asl_dir}/asl_dcm"  # Create the output directory if it doesn't exist
unzip -q "$asl_zip" -d "${asl_dir}/asl_dcm"

# Step 2: Unzip M0 zip file into a folder named 'M0_dcm'
mkdir -p "${m0_dir}/M0_dcm"  # Create the output directory if it doesn't exist
unzip -q "$m0_zip" -d "${m0_dir}/M0_dcm"

# Step 3: Run dcm2niix for ASL and M0 directories
# Convert DICOM files in asl_dcm and save in the asl folder
dcm2niix -f "%d_hasl" -z 1 -o "$asl_dir" "${asl_dir}/asl_dcm"
# Convert DICOM files in M0_dcm and save in the M0 folder
dcm2niix -f "%d_ref" -z 1 -o "$m0_dir" "${m0_dir}/M0_dcm"

# Step 4: Extract specific information from a DICOM file in 'asl_dcm'
dcm_file=$(find "${asl_dir}/asl_dcm" -type f -name "*.dcm" | head -n 1)  # Pick the first .dcm file

if [[ -z "$dcm_file" ]]; then
  echo "No DICOM file found in asl_dcm. Exiting."
  exit 1
fi

# Extract required values using awk and store them in variables
ld=$(iconv -f UTF-8 -t UTF-8//IGNORE "$dcm_file" | awk -F 'sWipMemBlock.alFree\\[0\\][[:space:]]*=[[:space:]]*' '{print $2}' | tr -d '[:space:]')
pld=$(iconv -f UTF-8 -t UTF-8//IGNORE "$dcm_file" | awk -F 'sWipMemBlock.alFree\\[1\\][[:space:]]*=[[:space:]]*' '{print $2}' | tr -d '[:space:]')
num_pld=$(iconv -f UTF-8 -t UTF-8//IGNORE "$dcm_file" | awk -F 'sWipMemBlock.alFree\\[2\\][[:space:]]*=[[:space:]]*' '{print $2}' | tr -d '[:space:]')
pldlin=$(iconv -f UTF-8 -t UTF-8//IGNORE "$dcm_file" | awk -F 'sWipMemBlock.alFree\\[3\\][[:space:]]*=[[:space:]]*' '{print $2}' | tr -d '[:space:]')
nbs=$(iconv -f UTF-8 -t UTF-8//IGNORE "$dcm_file" | awk -F 'sWipMemBlock.alFree\\[11\\][[:space:]]*=[[:space:]]*' '{print $2}' | tr -d '[:space:]')
m0_scale=$(iconv -f UTF-8 -t UTF-8//IGNORE "$dcm_file" | awk -F 'sWipMemBlock.alFree\\[19\\][[:space:]]*=[[:space:]]*' '{print $2}' | tr -d '[:space:]')

# Step 6: Store extracted values in a Python-readable file
output_file="${asl_dir}/extracted_values.json"  # JSON file to store the results
cat <<EOF > "$output_file"
{
  "ld": "$ld",
  "pld": "$pld",
  "num_pld": "$num_pld",
  "pldlin": "$pldlin",
  "nbs": "$nbs",
  "m0_scale": "10"
}
EOF

echo "Values extracted and saved to $output_file"
