# Hadamard ASL Self-Contained Processing Docker Container (HASLscp)

This GitHub repository contains a Docker container for processing multi-PLD, Hadamard-encoded Arterial Spin Labeling (HASL) MRI data without requiring a structural scan. The processing pipeline was developed at Penn Medicine by Manuel Taso and Jiekai Zhu. The Docker container and Flywheel gear were developed by Katie Jobson.

## Overview

This pipeline processes **Siemens Hadamard-encoded (time-encoded) pCASL data** and computes voxel-wise **cerebral blood flow (CBF)** and **arterial transit time (ATT)** maps. Two input files are required: the HASL timeseries data and the M0 calibration image.

Unlike single-PLD ASL, where CBF is calculated directly from one perfusion-weighted image, Hadamard encoding splits the labeling bolus into several sub-boli. Each sub-bolus is decoded into its own perfusion-weighted image with its own labeling duration (LD) and post-labeling delay (PLD). The resulting multi-delay signal is then fit with a kinetic model to estimate CBF and ATT together.

### Processing Steps

1. **DICOM to NIfTI conversion** using dcm2niix, and extraction of the acquisition parameters from the Siemens DICOM header
2. **M0 calibration volume extraction** (first volume of the M0 series)
3. **Motion correction** of the HASL series using FSL's mcflirt, and **skull stripping** of the M0 using FreeSurfer's mri_synthstrip
4. **T1 map generation** from the M0 series (optional, off by default)
5. **Hadamard decoding** of the HASL series into one perfusion-weighted image per sub-bolus
6. **Model fitting** of CBF and ATT using a multi-PLD tissue kinetic model (no intravascular component)
7. **Registration to template space** using ANTs, and warping of the atlases into subject space
8. **ROI-based analysis** of CBF and ATT with multiple brain atlases
9. **Weighted regional CBF and rCBF** for Alzheimer's-specific regions of interest
10. **PDF report generation** with visualizations, QC images and regional CBF/ATT tables

Steps 7–10 can be turned off with the `skip_extended` option.

### Acquisition Parameters

The following values are read from the Siemens `sWipMemBlock` fields of the first HASL DICOM file:

| Header field | Parameter | Description |
|--------------|-----------|-------------|
| `alFree[0]` | `ld` | Total labeling duration (microseconds) |
| `alFree[1]` | `pld` | Post-labeling delay (microseconds) |
| `alFree[2]` | `num_pld` | Number of sub-boli (1, 3 or 7) |
| `alFree[3]` | `pldlin` | Sub-bolus timing linearity (0–100) |
| `alFree[11]` | `nbs` | Number of background suppression pulses (recorded only, not used in the model) |

The M0 scaling factor (`m0_scale`) is fixed at 10, as all Siemens data is on a scale of 10.

### Hadamard Decoding

The number of encoding states depends on the number of sub-boli:

| Sub-boli (`num_pld`) | Encoding states |
|----------------------|-----------------|
| 1 | 2 (standard control/label) |
| 3 | 5 |
| 7 | 9 |

The timeseries is first averaged across repeats, giving one image per encoding state. The decoding matrix is then applied to get one perfusion-weighted image per sub-bolus, plus one full-bolus image from the control/label pair. Each decoded image is smoothed with a 2.5 mm Gaussian kernel.

The LD and PLD of each sub-bolus are calculated from the total LD, the PLD and `pldlin`:
- **Exponential timing** (`pldlin` = 0): sub-bolus durations are chosen so that each sub-bolus contributes an equal amount of signal, accounting for T1 decay of blood
- **Linear timing** (`pldlin` = 100): the total labeling duration is split into equal sub-boli
- Values in between give a weighted mix of the two

### CBF and ATT Quantification Model

For each sub-bolus *i*, with labeling duration LD<sub>i</sub> and post-labeling delay PLD<sub>i</sub>, the perfusion-weighted signal is modeled as:

$$
\Delta M_i = \frac{2 \cdot \alpha \cdot \alpha_{BS} \cdot T_{1t} \cdot M_{0a} \cdot CBF \cdot e^{-ATT/T_{1b}}}{6000} \cdot
\begin{cases}
0 & LD_i + PLD_i \le ATT \\
1 - e^{-(LD_i + PLD_i - ATT)/T_{1t}} & PLD_i \le ATT < LD_i + PLD_i \\
e^{-(PLD_i - ATT)/T_{1t}} - e^{-(LD_i + PLD_i - ATT)/T_{1t}} & ATT < PLD_i
\end{cases}
$$

Where:
- **M0a** = M0 · m0_scale / λ (equilibrium magnetization of arterial blood)
- **T1t** = tissue T1. This is the voxel-wise T1 map if `generate_t1` is on, otherwise a constant equal to T1b
- **ATT** = arterial transit time (seconds)

The model is fit to all sub-boli in every voxel inside the brain mask:
- Least-squares fit (mean squared error) with the Adam optimizer in PyTorch (learning rate 0.005)
- Up to 4000 iterations, stopping early when the change in loss is below 1e-6
- Initial values of CBF = 50 mL/100g/min and ATT = 1.5 s
- Upper bounds of CBF ≤ 200 mL/100g/min and ATT ≤ 3 s
- Voxels are fit in batches of 100, with 8 batches running in parallel

The overall R² of the fit is printed to the log. The model-predicted signal is also saved (`pwR_reconstructed.nii.gz`) so it can be compared with the measured signal.

Default parameters (all can be changed in the config):

| Parameter | Default | Description |
|-----------|---------|-------------|
| α (`alpha`) | 0.8 | Labeling efficiency for pCASL |
| α_BS (`alphaBS`) | 0.85 | Labeling efficiency loss from background suppression |
| λ (`lamb`) | 0.9 mL/g | Blood–brain partition coefficient |
| T1b (`T1b`) | 1.65 s | T1 of arterial blood at 3T |

CBF is output in units of mL/100g/min, and ATT in milliseconds.

### T1 Map Generation (Optional)

If `generate_t1` is on, a T1 map is calculated from the ratio of the second to the first volume of the M0 series. A lookup table of the inversion recovery signal is used (TI = 1978 ms, Trec = 5000 ms, T1 from 100 to 5000 ms). The M0 series must have at least two volumes for this step. The T1 map is used as the tissue T1 in the model, is shown in the PDF report, and is saved as an output (in seconds).

### Registration and ROI Analysis

The skull-stripped M0 is smoothed (σ = 1.5 mm) and registered to the skull-stripped BATS M0 template with ANTs (affine with mutual information, then SyN with cross-correlation). The inverse transform is used to warp each atlas into subject space with nearest-neighbor interpolation. Because the CBF and ATT maps share the M0 grid, the statistics are calculated in native space.

Atlases used for ROI statistics:

| Atlas | Description |
|-------|-------------|
| `arterial2` | Vascular (arterial) territories |
| `cortical` | Harvard-Oxford cortical atlas |
| `subcortical` | Harvard-Oxford subcortical atlas |
| `thalamus` | Thalamic nuclei |
| `landau` | Landau metaROI |
| `schaefer2018` | Schaefer 2018 cortical parcellation |

ROI statistics are calculated within an eroded brain mask. For every region the mean, standard deviation, voxel count and volume are reported. Regions with fewer than 10 voxels are left out of the formatted tables.

### Weighted Regional CBF and rCBF

Voxel-weighted mean CBF is calculated for:
- Whole brain (left and right cerebral cortex and white matter)
- Grey matter (left + right)
- White matter (left + right)
- PCC + precuneus
- Hippocampus (left + right)

Relative CBF (rCBF) is each of these values divided by the voxel-weighted mean CBF of the left and right putamen.

## Inputs

| Input | Description | Required |
|-------|-------------|----------|
| `asl` | HASL timeseries data (zipped DICOM folder) | Yes |
| `m0` | M0 calibration image (zipped DICOM folder). Must have at least 2 volumes if `generate_t1` is on. | Yes |
| `api_key` | Flywheel API key, provided automatically by Flywheel. Used to add the subject, session and project labels to the PDF report. | No |

## Configuration Parameters

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `T1b` | number | 1.65 | T1 of arterial blood (seconds) |
| `lamb` | number | 0.9 | Blood–brain partition coefficient λ (mL/g) |
| `alpha` | number | 0.8 | Labeling efficiency |
| `alphaBS` | number | 0.85 | Labeling efficiency loss from background suppression |
| `generate_t1` | boolean | false | Generate a T1 map from the M0 (step 4). If off, the model uses a constant T1 equal to T1b. |
| `skip_extended` | boolean | false | Skip registration, ROI statistics, visualization and PDF reports. When true, only the parameter maps are output. |
| `subject_id` | string | "" | Subject ID used to name outputs. If empty, the Flywheel subject label is used. |

## Outputs

| Output | Description |
|--------|-------------|
| `{subject_id}_CBF_estimates_no_intravas.nii.gz` | Quantitative CBF map (mL/100g/min) |
| `{subject_id}_ATT_estimates_no_intravas.nii.gz` | Arterial transit time map (ms) |
| `{subject_id}_pwR_reconstructed.nii.gz` | Model-predicted perfusion-weighted signal for each sub-bolus |
| `{subject_id}_t1.nii.gz` | T1 map in seconds (only if `generate_t1` is on) |
| `{subject_id}_output.pdf` | PDF report with CBF/ATT images, atlas overlays and regional tables |
| `{subject_id}_qc.pdf` | Quality control PDF |
| `stats/` | Directory containing regional CBF and ATT text files |
| `stats/cbf_<atlas>.txt`, `stats/att_<atlas>.txt` | Raw ROI statistics (label, mean, SD, voxels, volume) |
| `stats/formatted_cbf_<atlas>.txt`, `stats/formatted_att_<atlas>.txt` | Formatted ROI statistics tables |
| `stats/extracted_regions_combined.txt` | CBF values for Alzheimer's-related regions of interest (hippocampus, putamen, posterior cingulate, precuneus) |
| `stats/weighted_rcbf.txt` | Weighted regional CBF values (whole brain, grey/white matter, PCC+precuneus, hippocampus) |
| `stats/weighted_table.txt` | Weighted regional CBF values with ratio to putamen reference (rCBF) |
| `viz/` | Directory containing visualization images (CBF, ATT, T1 and atlas overlay mosaics) |
| `{subject_id}_final_output.zip` | Zipped output directory |
| `{subject_id}_work_dir.zip` | Zipped working directory with intermediate files (decoded perfusion-weighted images, transforms, warped atlases, etc.) for troubleshooting |

If no subject ID is supplied in the config, and none is found in the Flywheel metadata, the outputs will not include a subject ID.

If `skip_extended` is on, only the CBF, ATT, pwR_reconstructed and (if generated) T1 maps are output, along with the zip files.

## Downloading and Installing the Docker Container

1. **Install Docker** (if not already installed): https://docs.docker.com/get-docker/

2. **Pull the container from Docker Hub:**

```bash
docker pull kjobson/haslscp:0.5.0
```

3. **Verify the image was downloaded:**

```bash
docker images kjobson/haslscp
```

> **Note:** While this container can be run standalone via `docker run`, it was primarily developed to serve as a Flywheel gear. As a result, file paths (e.g. `/flywheel/v0/input/<input name>/`, `/flywheel/v0/output`, `/flywheel/v0/config.json`) follow Flywheel's expected directory structure rather than a generic Docker convention.

> **Note:** The image is built for `linux/amd64`. On Apple Silicon Macs, add `--platform linux/amd64` to the `docker run` command. The model fit runs 8 parallel jobs, so give Docker at least 8 CPUs if possible.

## Examples of Running the Docker Container

### Config File

The pipeline reads its model parameters and options from a Flywheel-style `config.json`. When running locally, create one that follows the same layout as Flywheel, for example:

```json
{
  "config": {
    "T1b": 1.65,
    "lamb": 0.9,
    "alpha": 0.8,
    "alphaBS": 0.85,
    "generate_t1": false,
    "skip_extended": false,
    "subject_id": "sub-01"
  },
  "inputs": {
    "asl": {
      "base": "file",
      "location": {
        "name": "hasl_dicom.zip",
        "path": "/flywheel/v0/input/asl/hasl_dicom.zip"
      }
    },
    "m0": {
      "base": "file",
      "location": {
        "name": "m0_dicom.zip",
        "path": "/flywheel/v0/input/m0/m0_dicom.zip"
      }
    }
  }
}
```

No `api_key` is needed locally. Without it, the Flywheel metadata step is skipped.

### Basic Usage

Put each input file in its own folder and mount the folders at `/flywheel/v0/input/asl` and `/flywheel/v0/input/m0`:

```bash
docker run --rm \
           -v /path/to/config.json:/flywheel/v0/config.json \
           -v /path/to/asl:/flywheel/v0/input/asl \
           -v /path/to/m0:/flywheel/v0/input/m0 \
           -v /path/to/output:/flywheel/v0/output \
           kjobson/haslscp:0.5.0
```

> **Important:** Do not mount a folder over the whole `/flywheel/v0/input` directory. The container stores the template and atlases in `/flywheel/v0/input/std`, and mounting over `/flywheel/v0/input` will hide them. Mount each input into its own subfolder as shown above.

### Overriding the Input Paths

The input paths in the config can be overridden with the `-a` and `-m` flags:

```bash
docker run --rm \
           -v /path/to/config.json:/flywheel/v0/config.json \
           -v /path/to/asl:/flywheel/v0/input/asl \
           -v /path/to/m0:/flywheel/v0/input/m0 \
           -v /path/to/output:/flywheel/v0/output \
           kjobson/haslscp:0.5.0 \
           -a /flywheel/v0/input/asl/hasl_dicom.zip \
           -m /flywheel/v0/input/m0/m0_dicom.zip
```

### CBF and ATT Only (Skip Extended Analysis)

To output only the parameter maps without registration, atlas extraction or PDF generation, set `"skip_extended": true` in `config.json` and run the container as in [Basic Usage](#basic-usage).

### With T1 Map Generation

To generate a T1 map from the M0 and use it as the tissue T1 in the model, set `"generate_t1": true` in `config.json`. The M0 series must contain at least two volumes.

### Keeping the Working Directory

Intermediate files are already included in `{subject_id}_work_dir.zip`. To also keep the unzipped working directory on your machine, mount a folder at `/flywheel/v0/work`:

```bash
docker run --rm \
           -v /path/to/config.json:/flywheel/v0/config.json \
           -v /path/to/asl:/flywheel/v0/input/asl \
           -v /path/to/m0:/flywheel/v0/input/m0 \
           -v /path/to/output:/flywheel/v0/output \
           -v /path/to/work:/flywheel/v0/work \
           kjobson/haslscp:0.5.0
```

### Command Line Options

| Option | Description |
|--------|-------------|
| `-c` | Path to the config JSON file inside the container (default: `/flywheel/v0/config.json`) |
| `-a` | Path to the HASL DICOM zip (overrides `inputs.asl` in the config) |
| `-m` | Path to the M0 DICOM zip (overrides `inputs.m0` in the config) |

All other settings (model parameters, `generate_t1`, `skip_extended`, `subject_id`) are read from the `config` section of the config file. The config file is required.

## Examples of Uploading the Container as a Flywheel Gear

### Prerequisites

1. Install the Flywheel CLI: https://docs.flywheel.io/CLI/
2. Log in to your Flywheel instance: `fw login <your-api-key>`
3. Edit the manifest file to fit with your specifications - you may have to change your username in place of `kjobson`

### Building and Uploading

1. **Build the Docker image:**

```bash
fw-beta gear build .
```

2. **Test**

```bash
fw-beta gear run .
```

3. **Upload to Flywheel:**

```bash
fw-beta gear upload .
```

This command reads the `manifest.json` and uploads the gear to your Flywheel instance.

### Running on Flywheel

1. Navigate to your session containing HASL data
2. Click "Run Gear" and select "HASL Multi-PLD Processing"
3. Select the HASL DICOM zip as the `asl` input and the M0 DICOM zip as the `m0` input
4. Configure parameters if needed (the defaults are suitable for most 3T data)
5. Run the analysis

The subject, session and project labels are added to the PDF report automatically. The scan date is read from the session label, which is expected to be in the format `<subject>x<scan date>x3Tx<study name>`. If the session label is in a different format, the scan date will be shown as "Unknown".

## Software Dependencies

The container includes:

- **FreeSurfer 7.4.1** - skull stripping (mri_synthstrip)
- **FSL 6.0.7.1** - motion correction, image math, ROI statistics
- **ANTs 2.5.4** - nonlinear registration
- **dcm2niix** - DICOM to NIfTI conversion
- **Python 3** with: PyTorch (CPU), joblib, scipy, nibabel, numpy (<2.0), matplotlib, nilearn, reportlab, transforms3d, flywheel-sdk

## Citation

If you use this pipeline, please cite the relevant software packages and acknowledge the developers.

Relevant methods references:
- Buxton RB, et al. A general kinetic model for quantitative perfusion imaging with arterial spin labeling. *Magn Reson Med.* 1998;40(3):383-396.
- Alsop DC, et al. Recommended implementation of arterial spin-labeled perfusion MRI for clinical applications. *Magn Reson Med.* 2015;73(1):102-116.
- Hoopes A, et al. SynthStrip: skull-stripping for any brain image. *NeuroImage.* 2022;260:119474.
- Schaefer A, et al. Local-global parcellation of the human cerebral cortex from intrinsic functional connectivity MRI. *Cereb Cortex.* 2018;28(9):3095-3114.

## Contact

For questions, issues, or feedback, please contact Katie Jobson at jobsonk@pennmedicine.upenn.edu.

## License

MIT License
