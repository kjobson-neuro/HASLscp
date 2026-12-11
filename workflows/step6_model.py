import json
import os
import time
import gc
import argparse
import torch
import numpy as np
import nibabel as nib
from joblib import Parallel, delayed, parallel_backend

os.environ['KMP_DUPLICATE_LIB_OK']='True'
# Set environment variables to control threading
os.environ["OMP_NUM_THREADS"] = "1"
os.environ["MKL_NUM_THREADS"] = "1"
os.environ["NUMEXPR_MAX_THREADS"] = "1"
torch.set_num_threads(1)

parser = argparse.ArgumentParser(description="Fit the multi-PLD tissue model for ATT and CBF (no intravascular component)")
parser.add_argument("--asl-dir", required=True, help="Folder with pwR.nii.gz, extracted_values.json, ld_pld_values.npz and the *_hasl.json sidecar")
parser.add_argument("--m0-dir", required=True, help="Folder with mask.nii.gz, m0_calibration_strpd.nii.gz and (optional) t1.nii.gz")
parser.add_argument("--meta", required=True, help="JSON file with the model parameters (T1b, lamb, alpha, alphaBS)")
parser.add_argument("--out-dir", required=True, help="Folder to write the parameter maps into")
args = parser.parse_args()

# File paths
MASK_FILE = os.path.join(args.m0_dir, "mask.nii.gz")
M0_FILE = os.path.join(args.m0_dir, "m0_calibration_strpd.nii.gz")
PW_FILE = os.path.join(args.asl_dir, "pwR.nii.gz")
T1_FILE = os.path.join(args.m0_dir, "t1.nii.gz")
EXTRACTED_VALUES_FILE = os.path.join(args.asl_dir, "extracted_values.json")
META_FILE = args.meta
OUTPUT_FOLDER = args.out_dir

# Output file paths
ATT_NII_FILE = os.path.join(OUTPUT_FOLDER, "ATT_estimates_no_intravas.nii.gz")
CBF_NII_FILE = os.path.join(OUTPUT_FOLDER, "CBF_estimates_no_intravas.nii.gz")

# Make sure output folder exists
os.makedirs(OUTPUT_FOLDER, exist_ok=True)

# Load required parameters
with open(EXTRACTED_VALUES_FILE, "r") as f:
    m0_scale = float(json.load(f)["m0_scale"])

for filename in os.listdir(args.asl_dir):
    if filename.endswith('_hasl.json'):
        with open(os.path.join(args.asl_dir, filename), 'r') as file:
            data = json.load(file)
        if 'SPIRAL_V20_GE_Hwem' in data.get('PulseSequenceDetails', ''):
            m0_scale = 10
            print("Older version sequence, set M0_scale=default value 10")

with open(META_FILE, "r") as f:
    meta_data = json.load(f)
T1b = float(meta_data["T1b"])
lamb = float(meta_data["lamb"])
alpha = float(meta_data["alpha"])
alphaBS = float(meta_data["alphaBS"])

scaling_factor = 6000
convergence_threshold = 1e-6
max_iterations = 4000
batch_size = 100
n_jobs = 8

device = torch.device("cpu")

ld_pld = np.load(os.path.join(args.asl_dir, "ld_pld_values.npz"))
LD = torch.tensor(ld_pld["ld_arr_sub"], dtype=torch.float32)
PLD = torch.tensor(ld_pld["pld_arr_sub"], dtype=torch.float32)
print("LD: ",LD)
print("PLD: ",PLD)

# Load masks and maps
mask = nib.load(MASK_FILE).get_fdata()
mask_affine = nib.load(MASK_FILE).affine
M0 = nib.load(M0_FILE).get_fdata()
pw_data = nib.load(PW_FILE).get_fdata()[..., :-1]
T1_data = nib.load(T1_FILE).get_fdata() if os.path.exists(T1_FILE) else np.full_like(M0, T1b, dtype=np.float32)

# Prepare masked and scaled data
M0a_masked = (M0 * mask) / lamb * m0_scale
pw_masked = pw_data * mask[..., None]
T1t_masked = T1_data * mask

valid_voxel_indices = np.column_stack(np.where(mask > 0))
total_valid_voxels = len(valid_voxel_indices)
print(f"Total valid voxels: {total_valid_voxels}")

pw_valid = pw_masked[mask > 0]
M0a_valid = M0a_masked[mask > 0]
T1t_valid = T1t_masked[mask > 0]


def optimize_batch(start, end, batch_index):
    si_vals_batch = pw_valid[start:end]
    M0a_batch = torch.tensor(M0a_valid[start:end], dtype=torch.float32)
    T1t_batch = torch.tensor(T1t_valid[start:end], dtype=torch.float32)

    class BatchCBFModel(torch.nn.Module):
        def __init__(self, batch_size):
            super().__init__()
            self.ATT_raw = torch.nn.Parameter(torch.ones(batch_size) * torch.log(torch.tensor(1.5)))
            self.CBF_raw = torch.nn.Parameter(torch.ones(batch_size) * torch.log(torch.tensor(50.0)))

        def forward(self, LD, PLD, M0a_batch, T1t_batch):
            CBF = torch.clamp(torch.exp(self.CBF_raw), max=200.0)
            ATT = torch.clamp(torch.exp(self.ATT_raw), max=3.0)

            LD_PLD_sum = LD[None, :] + PLD[None, :]
            SI_diff = torch.zeros_like(LD_PLD_sum)

            cond2 = (ATT[:, None] < LD_PLD_sum) & (LD_PLD_sum <= (ATT[:, None] + LD[None, :]))
            cond3 = ATT[:, None] < PLD[None, :]

            SI_diff = torch.where(
                cond2,
                (2 * alpha * alphaBS * T1t_batch[:, None] * M0a_batch[:, None] * CBF[:, None]
                 * torch.exp(-ATT[:, None] / T1b)
                 * (1 - torch.exp(-(LD_PLD_sum - ATT[:, None]) / T1t_batch[:, None]))) / scaling_factor,
                SI_diff)

            SI_diff = torch.where(
                cond3,
                (2 * alpha * alphaBS * T1t_batch[:, None] * M0a_batch[:, None] * CBF[:, None]
                 * torch.exp(-ATT[:, None] / T1b)
                 * (torch.exp(-(PLD[None, :] - ATT[:, None]) / T1t_batch[:, None])
                    - torch.exp(-(LD_PLD_sum - ATT[:, None]) / T1t_batch[:, None]))) / scaling_factor,
                SI_diff)

            return SI_diff

    model = BatchCBFModel(end - start).to(device)
    optimizer = torch.optim.Adam(model.parameters(), lr=0.005)
    loss_fn = torch.nn.MSELoss()
    si_tensor_batch = torch.tensor(si_vals_batch, dtype=torch.float32)

    prev_loss = None
    for epoch in range(max_iterations):
        optimizer.zero_grad()
        predictions = model(LD, PLD, M0a_batch, T1t_batch)
        loss = loss_fn(predictions, si_tensor_batch)
        loss.backward()
        optimizer.step()

        with torch.no_grad():
            model.ATT_raw.data.clamp_(max=torch.log(torch.tensor(3.0)))
            model.CBF_raw.data.clamp_(max=torch.log(torch.tensor(200.0)))

        if prev_loss is not None and abs(prev_loss - loss.item()) < convergence_threshold:
            break
        prev_loss = loss.item()

    if batch_index % 20 == 0:
        time.sleep(2)
        print(f"Batch {batch_index} complete.")

    gc.collect()  # Free memory
    return (model.ATT_raw.exp().detach().numpy(),
            model.CBF_raw.exp().detach().numpy(),
            model(LD, PLD, M0a_batch, T1t_batch).detach().numpy(),  # predicted
            si_tensor_batch.numpy() ) # true signal)

def simulate_signal(ATT, CBF, M0a, T1t, LD, PLD):
    # Convert inputs to torch tensors
    ATT = torch.tensor(ATT, dtype=torch.float32)

    CBF = torch.tensor(CBF, dtype=torch.float32)
    M0a = torch.tensor(M0a, dtype=torch.float32)
    T1t = torch.tensor(T1t, dtype=torch.float32)

    # Number of voxels and timepoints
    N = ATT.shape[0]
    T = LD.shape[0]

    # Expand LD and PLD for broadcasting
    LD = LD[None, :]       # Shape: [1, T]
    PLD = PLD[None, :]     # Shape: [1, T]
    LD_PLD_sum = LD + PLD  # Shape: [1, T]

    # Expand voxel-wise parameters to [N, 1] for broadcasting
    ATT = ATT[:, None]
    CBF = CBF[:, None]
    M0a = M0a[:, None]
    T1t = T1t[:, None]

    # Broadcast LD_PLD_sum to [N, T]
    LD_PLD_sum = LD_PLD_sum.expand(N, T)
    PLD = PLD.expand(N, T)
    LD = LD.expand(N, T)

    # Conditions
    cond2 = (ATT < LD_PLD_sum) & (LD_PLD_sum <= (ATT + LD))
    cond3 = ATT < PLD

    # Initialize signal array
    si = torch.zeros((N, T), dtype=torch.float32)

    # Apply model equations
    si = torch.where(
        cond2,
        (2 * alpha * alphaBS * T1t * M0a * CBF * torch.exp(-ATT / T1b)
         * (1 - torch.exp(-(LD_PLD_sum - ATT) / T1t))) / scaling_factor,
        si
    )

    si = torch.where(
        cond3,
        (2 * alpha * alphaBS * T1t * M0a * CBF * torch.exp(-ATT / T1b)
         * (torch.exp(-(PLD - ATT) / T1t) - torch.exp(-(LD_PLD_sum - ATT) / T1t))) / scaling_factor,
        si
    )


    return si.numpy()  # Final shape: [N, T]




if __name__ == "__main__":
    total_batches = (total_valid_voxels + batch_size - 1) // batch_size
    print(f"Total batches: {total_batches}")

    with parallel_backend("loky", n_jobs=n_jobs):
        results = Parallel()(delayed(optimize_batch)(
            start,
            min(start + batch_size, total_valid_voxels),
            batch_idx
        ) for batch_idx, start in enumerate(range(0, total_valid_voxels, batch_size)))

    ATT_estimates = np.concatenate([r[0] for r in results])
    CBF_estimates = np.concatenate([r[1] for r in results])

    predicted_signals = np.concatenate([r[2] for r in results], axis=0)
    true_signals = np.concatenate([r[3] for r in results], axis=0)

    # Compute R2 score
    ss_res = np.sum((true_signals - predicted_signals) ** 2)
    ss_tot = np.sum((true_signals - np.mean(true_signals)) ** 2)
    r2_score = 1 - (ss_res / ss_tot)

    print(f"Overall R2 Score: {r2_score:.4f}")

    predicted_pwR = simulate_signal(
        ATT_estimates,
        CBF_estimates,
        M0a_valid,
        T1t_valid,
        LD,
        PLD
    )

    shape_4d = mask.shape + (predicted_pwR.shape[1],)  # (X, Y, Z, timepoints)
    fake_pwR_full = np.zeros(shape_4d, dtype=np.float32)

    # Fill only the valid voxels
    for i, (x, y, z) in enumerate(valid_voxel_indices):
        fake_pwR_full[x, y, z, :] = predicted_pwR[i]

    nib.save(nib.Nifti1Image(fake_pwR_full, mask_affine), os.path.join(OUTPUT_FOLDER, "pwR_reconstructed.nii.gz"))
    print("Fake pwR image saved.")



    # Reconstruct full-volume arrays
    shape = mask.shape
    ATT_full = np.zeros(shape, dtype=np.float32)

    CBF_full = np.zeros(shape, dtype=np.float32)

    ATT_full[valid_voxel_indices[:, 0], valid_voxel_indices[:, 1], valid_voxel_indices[:, 2]] = ATT_estimates*1000
    CBF_full[valid_voxel_indices[:, 0], valid_voxel_indices[:, 1], valid_voxel_indices[:, 2]] = CBF_estimates

    nib.save(nib.Nifti1Image(ATT_full, mask_affine), ATT_NII_FILE)
    nib.save(nib.Nifti1Image(CBF_full, mask_affine), CBF_NII_FILE)

    print("Processing complete and results saved.")
