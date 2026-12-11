import os
import argparse
import numpy as np
import nibabel as nib
import scipy

parser = argparse.ArgumentParser(description="Generate a T1 map from the M0 image")
parser.add_argument("--m0", required=True, help="Raw M0 image (*_ref.nii.gz) with at least 2 volumes")
parser.add_argument("--mask", required=True, help="Brain mask from skull stripping")
parser.add_argument("--out-dir", required=True, help="Folder to write t1.nii.gz into")
args = parser.parse_args()

# Take in file as input
nameref = args.m0
print(f"Using reference file: {nameref}")

# Load the reference data
ref_data = nib.load(nameref).get_fdata().astype(np.float64)

# Load the mask file
mask_file = args.mask
mask_img = nib.load(mask_file)
mask_data = mask_img.get_fdata().astype(np.float64)

# Constants
T1 = np.arange(100, 5010, 10)
trec = 5000
TI = 1978

# Calculate z values
z = (1 - 2 * np.exp(-TI / T1) + np.exp(-trec / T1)) / (1 - np.exp(-trec / T1))

# Calculate ratio
ratio = ref_data[:, :, :, 1] / ref_data[:, :, :, 0]
ratio[ratio == 0] = np.min(z)
ratio[ratio >= 1] = np.max(z)

# Interpolation
f = scipy.interpolate.interp1d(z, T1, fill_value='extrapolate')
t1 = f(ratio)
t1[np.isnan(t1)] = 0
t1 = t1 * mask_data

# Save the resulting T1 map
nii = nib.load(mask_file)
nii.header.set_data_dtype(np.float32)
nii_data = np.asarray(t1 / 1000, dtype=np.float32)
nii_img = nib.Nifti1Image(nii_data, nii.affine, nii.header)
out = args.out_dir
output_file = os.path.join(out, 't1.nii.gz')
nib.save(nii_img, output_file)

print(f"T1 map saved as: {output_file}")
