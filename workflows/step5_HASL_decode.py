import os
import sys
import json
import argparse
import numpy as np
import nibabel as nib
from scipy.ndimage import convolve


def auxil_asl_calc_ld_pld(ld_tot, pld_tot, pld_num, pld_lin, T1b):
    """
    Calculate LD and PLD arrays for ASL.

    Parameters:
    ld_tot (float): Total labeling duration.
    pld_tot (float): Total post-labeling delay.
    pld_num (int): Number of PLD segments.
    pld_lin (float): Linear interpolation factor (0 to 1).
    T1b (float): T1 relaxation time of blood.

    Returns:
    tuple: ld (list), pld (list)
    """
    # Calculate total signal and signal per segment
    sig_total = np.exp(-pld_tot / T1b) * (1 - np.exp(-ld_tot / T1b))
    sig_seg = sig_total / pld_num

    # Initialize exponential PLD and LD arrays
    pldE = [pld_tot]
    ldE = [-T1b * np.log(1 - sig_seg * np.exp(pldE[0] / T1b))]

    # Calculate exponential PLD and LD values for each segment
    for idx in range(1, pld_num):
        pldE.append(ldE[idx - 1] + pldE[idx - 1])
        ldE.append(-T1b * np.log(1 - sig_seg * np.exp(pldE[idx] / T1b)))

    # Calculate linear PLD and LD values
    ldL = ld_tot / pld_num
    pldL = np.arange(pld_tot, pld_tot + ldL * pld_num, ldL)

    # Interpolate between linear and exponential values
    pld = pld_lin * np.array(pldL) + (1 - pld_lin) * np.array(pldE)
    ld = pld_lin * ldL + (1 - pld_lin) * np.array(ldE)

    print("PLD: ",pld)
    print("LD : ",ld)

    return ld.tolist(), pld.tolist()


def msk_gen_kernel_gaussian(voxel_xyz, radius_r):
    """
    Generate a Gaussian kernel mask for the given voxel dimensions and radius.

    Parameters:
        voxel_xyz (list or array): Voxel size in [x, y, z].
        radius_r (float): Radius of the Gaussian kernel.

    Returns:
        numpy.ndarray: 3D Gaussian kernel.
    """
    # Compute the radius for each dimension
    radius_xyz = radius_r * np.ones(len(voxel_xyz))

    # Compute the size of the kernel
    size_xyz = (np.ceil(radius_xyz / voxel_xyz) * 2 + 1).astype(int)

    # Compute the center of the kernel
    center_xyz = (size_xyz + 1) / 2

    # Create a 3D distance array
    dist = np.zeros(size_xyz)

    # Fill in the distances
    for ix in range(size_xyz[0]):
        for iy in range(size_xyz[1]):
            for iz in range(size_xyz[2]):
                dist_curr = 0
                dist_curr += ((ix + 1 - center_xyz[0]) * voxel_xyz[0]) ** 2
                dist_curr += ((iy + 1 - center_xyz[1]) * voxel_xyz[1]) ** 2
                dist_curr += ((iz + 1 - center_xyz[2]) * voxel_xyz[2]) ** 2
                dist[ix, iy, iz] = np.sqrt(dist_curr)

    # Generate the Gaussian mask
    msk = np.exp(-dist**2 / radius_r**2)

    # Normalize the mask so it sums to 1
    msk /= np.sum(msk)

    return msk

def auxil_asl_mean(img_in, state_num):
    """
    Compute the mean of ASL images across phases based on the state number.

    Parameters:
        img_in (numpy.ndarray): Input ASL image (4D array).
        

    Returns:
        numpy.ndarray: Output ASL image (mean-compressed along the phase dimension).
    """
    # Get the dimensions of the input image
    img_size = img_in.shape

    # Extract the number of phases and states
    phase_num = img_size[-1]

    # Define the output image size
    img_out_size = list(img_size)
    img_out_size[-1] = state_num

    # Reshape input image to 2D: [all spatial dimensions, phase_num]
    img_in_reshaped = img_in.reshape(-1, phase_num)

    # Initialize output image with zeros
    img_out = np.zeros((img_in_reshaped.shape[0], state_num))

    # Compute the mean for each state
    for idx in range(state_num):
        img_out[:, idx] = np.mean(img_in_reshaped[:, idx::state_num], axis=1)

    # Reshape the output image back to the original spatial dimensions with reduced phase dimension
    img_out = img_out.reshape(img_out_size)

    return img_out



def auxil_hasl_decode(hasl_in, state_num, pld_num):
    """
    Decode HASL input data based on the decoding matrix determined by state_num.

    Parameters:
        hasl_in (numpy.ndarray): Input HASL data (4D or reshaped 2D array).

    Returns:
        numpy.ndarray: Decoded HASL output data.
    """
    # Define decoding matrices
    hasl_decode_mat1 = np.array([
        [-1, 1],
        [-1, 1]
    ])

    hasl_decode_mat3 = (1 / 3) * np.array([
        [-1,  1,  1,  1, -2],
        [-1,  1, -2,  1,  1],
        [-1,  1,  1, -2,  1],
        [-3,  3,  0,  0,  0]
    ])

    hasl_decode_mat7 = (1 / 16) * np.array([
        [-1,   4,  3,  3, -5,  3, -5, -5,  3],
        [-1,   4, -5,  3,  3,  3,  3, -5, -5],
        [-1,   4,  3, -5,  3,  3, -5,  3, -5],
        [-1,   4, -5, -5, -5,  3,  3,  3,  3],
        [-1,   4,  3,  3, -5, -5,  3,  3, -5],
        [-1,   4, -5,  3,  3, -5, -5,  3,  3],
        [-1,   4,  3, -5,  3, -5,  3, -5,  3],
        [-16, 16,  0,  0,  0,  0,  0,  0,  0]
    ])


    # Select the appropriate decoding matrix
    hasl_decode_mat = None
    if state_num == 2:
        hasl_decode_mat = hasl_decode_mat1
    elif state_num == 5:
        hasl_decode_mat = hasl_decode_mat3
    elif state_num == 9:
        hasl_decode_mat = hasl_decode_mat7
    else:
        raise ValueError(f"Unsupported state_num: {state_num}")

    # Transpose the decoding matrix (to match MATLAB's behavior)
    hasl_decode_mat = hasl_decode_mat.T

    # Get input size and prepare output size
    hasl_in_size = hasl_in.shape
    hasl_out_size = list(hasl_in_size)
    hasl_out_size[-1] = pld_num + 1

    # Reshape input for matrix multiplication
    hasl_in_reshaped = hasl_in.reshape(-1, state_num)

    # Apply decoding matrix
    hasl_out = np.dot(hasl_in_reshaped, hasl_decode_mat)

    # Reshape output back to the original dimensions, but with the modified last dimension
    hasl_out = hasl_out.reshape(hasl_out_size)

    return hasl_out

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Decode Hadamard-encoded ASL into perfusion-weighted images")
    parser.add_argument("--asl-dir", required=True, help="Folder with extracted_values.json and hasl_registered.nii.gz; outputs are written here too")
    parser.add_argument("--meta", required=True, help="JSON file with the model parameters (T1b, lamb)")
    args = parser.parse_args()

    # Read the JSON file
    para_json_path = os.path.join(args.asl_dir, "extracted_values.json")

    with open(para_json_path, "r") as file:
        paras = json.load(file)

    ld = float(paras['ld'])/1e6
    pld = float(paras['pld'])/1e6
    num_pld = int(paras['num_pld'])
    pldlin = float(paras['pldlin'])/100
    
    print('ld:',ld,' pld:',pld,' num_pld:',num_pld,' pldlin:',pldlin)

    meta_json_path = args.meta
    with open(meta_json_path, "r") as file:
        metas = json.load(file)

    print(metas)
    T1b = metas['T1b']
    lamb = metas['lamb']
    
    hasl_file = os.path.join(args.asl_dir, "hasl_registered.nii.gz")
    hasl_nii = nib.load(hasl_file)

    state_num = 2 # initialize
    if num_pld == 1:
        state_num = 2
    elif num_pld == 3:
        state_num = 5
    elif num_pld == 7:
        state_num = 9

    ld_arr_sub, pld_arr_sub = auxil_asl_calc_ld_pld(ld, pld, num_pld, pldlin, T1b)
    np.savez(os.path.join(args.asl_dir, "ld_pld_values.npz"), ld_arr_sub=ld_arr_sub, pld_arr_sub=pld_arr_sub)
    ld_arr = ld_arr_sub + [ld]
    pld_arr = pld_arr_sub + [pld]

    asl_img = np.asarray(hasl_nii.get_fdata(), dtype=np.float64)
    asl_img = auxil_asl_mean(asl_img, state_num)
    pw_img = auxil_hasl_decode(asl_img, state_num, num_pld)

    pixdim = hasl_nii.header['pixdim'][1:4]
    flt_kernel = msk_gen_kernel_gaussian(pixdim, 2.5)

    pw_img_convolved = np.empty_like(pw_img)

    for i in range(pw_img.shape[-1]):  # Loop over the 4th dimension
        pw_img_convolved[:, :, :, i] = convolve(pw_img[:, :, :, i], flt_kernel, mode='constant', cval=0.0)
    pw_img = np.abs(pw_img_convolved)

    nii_new = nib.Nifti1Image(pw_img, affine=hasl_nii.affine, header=hasl_nii.header.copy())
    nii_new.header['dim'][4] = num_pld + 1
    save_path = os.path.join(args.asl_dir, "pwR.nii.gz")
    nib.save(nii_new, save_path)

    print(f"Saved perfusion weighted image to: {save_path}")





