#!/bin/bash

# Usage: step7_register.sh <m0_dir> <std_dir> <work_dir>
# Registers the skull-stripped M0 to the skull-stripped M0 template,
# then warps the atlases into subject space
m0_dir="$1"
std_dir="$2"
work_dir="$3"

# ROI atlases for statistical analysis
roi_list=("arterial2" "cortical" "subcortical" "thalamus" "landau" "schaefer2018")

m0_strpd_file="${m0_dir}/m0_calibration_strpd.nii.gz"
mask_file="${m0_dir}/mask.nii.gz"
template_file="${std_dir}/batsasl/bats_m0_strped.nii.gz"

# Smoothing M0 in subject space before registration
fslmaths "$m0_strpd_file" -s 1.5 -mas "$mask_file" "${work_dir}/s_m0.nii.gz"

"${ANTSPATH}/antsRegistration" \
    --dimensionality 3 \
    --transform "Affine[0.25]" \
    --metric "MI[${template_file},${work_dir}/s_m0.nii.gz,1,32]" \
    --convergence 100x20 \
    --shrink-factors 4x1 \
    --smoothing-sigmas 2x0mm \
    --transform "SyN[0.1]" \
    --metric "CC[${template_file},${work_dir}/s_m0.nii.gz,1,1]" \
    --convergence 40x20 \
    --shrink-factors 2x1 \
    --smoothing-sigmas 2x0mm \
    --output "[${work_dir}/ind2temp,${work_dir}/ind2temp_warped.nii.gz,${work_dir}/temp2ind_warped.nii.gz]" \
    --collapse-output-transforms 1 \
    --interpolation BSpline \
    -v 1

echo "ANTs Registration finished"

# Warping atlases into subject space (M0 grid, which CBF and ATT share)
for roi in "${roi_list[@]}"; do
    "${ANTSPATH}/WarpImageMultiTransform" 3 \
        "${std_dir}/${roi}.nii.gz" \
        "${work_dir}/w_${roi}.nii.gz" \
        -R "$m0_strpd_file" \
        --use-NN \
        -i "${work_dir}/ind2temp0GenericAffine.mat" \
        "${work_dir}/ind2temp1InverseWarp.nii.gz"
done

# Eroded mask for ROI statistics
fslmaths "$mask_file" -ero "${m0_dir}/mask_ero.nii.gz"
