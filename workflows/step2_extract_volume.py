import os
import argparse
import nibabel as nib

parser = argparse.ArgumentParser(description="Extract the first volume of the M0 image")
parser.add_argument("--m0-dir", required=True, help="Folder with the *_ref.nii.gz M0 image; output is written here too")
args = parser.parse_args()

# Define the input directory and file pattern
input_dir = args.m0_dir
file_pattern = "_ref.nii.gz"
output_file = os.path.join(input_dir, "m0_calibration.nii.gz")

# Find all files that match the pattern in the directory
matching_files = [f for f in os.listdir(input_dir) if f.endswith(file_pattern)]

# Check if there is exactly one matching file
if len(matching_files) == 0:
    raise FileNotFoundError(f"No files ending with '{file_pattern}' found in '{input_dir}'.")
elif len(matching_files) > 1:
    raise ValueError(f"More than one file ending with '{file_pattern}' found in '{input_dir}': {matching_files}")

# Load the single matching file
input_file = os.path.join(input_dir, matching_files[0])
m0 = nib.load(input_file)

# Extract the image data and the first volume
data = m0.get_fdata()

# Check if the data is 4D or 3D and handle accordingly
if data.ndim == 4:
    first_volume = data[:, :, :, 0]  # Extract the first volume for 4D data
elif data.ndim == 3:
    first_volume = data  # Use the single volume directly for 3D data

# Create a new NIfTI image with the first volume
m0_1 = nib.Nifti1Image(first_volume, m0.affine, m0.header)

# Update header information
m0_1.header['dim'][0] = 3  # Set the dimensionality to 3 (x, y, z)
m0_1.header['dim'][4] = 1  # Set the number of volumes to 1

# Save the new NIfTI file
nib.save(m0_1, output_file)

print(f"First volume extracted and saved as '{output_file}'.")
