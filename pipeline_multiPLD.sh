#!/bin/bash

## pipeline created by Manuel Taso & Jiekai Zhu
## wrapper script edited and gear uploaded to FW by krj

##
### Minimal ASL multi-PLD Pre-processing
##

# Load config or inputs manually
CmdName=$(basename "$0")
Syntax="${CmdName} [-c config][-a ASLZip][-n][-m M0Zip][-v]"
function sys {
	[ -n "${opt_n}${opt_v}" ] && echo "$@" 1>&2
	[ -n "$opt_n" ] || "$@"
}
while getopts a:c:i:m:n:v arg
do
	case "$arg" in
		a|c|m|n|v)
			eval "opt_${arg}='${OPTARG:=1}'"
			;;
	esac
done
shift $(( $OPTIND - 1))

# Check if there is a config
# If so, load info from config,
# If not, load data manually
if [ -n "$opt_c" ]
then
	ConfigJsonFile="$opt_c"
else
	ConfigJsonFile="${FLYWHEEL:=.}/config.json"
fi

if [ -n "$opt_a" ]; then
	asl_zip="$opt_a"
else
	asl_zip=$( jq '.inputs.asl.location.path' "$ConfigJsonFile" | tr -d '"' )
fi

if [ -n "$opt_m" ]; then
        m0_zip="$opt_m"
else
        m0_zip=$( jq '.inputs.m0.location.path' "$ConfigJsonFile" | tr -d '"' )
fi

# Optional T1 map generation (off by default)
generate_t1=$( jq '.config.generate_t1' "$ConfigJsonFile" )

# Skip extended analysis: registration, ROI stats, viz and PDF (off by default)
skip_extended=$( jq -r '.config.skip_extended // false' "$ConfigJsonFile" )

# Subject ID used to name outputs (falls back to Flywheel metadata)
subject_id_input=$( jq -r '.config.subject_id // empty' "$ConfigJsonFile" )

# ROI atlases included in visualization/PDF output (without thalamus)
viz_roi_list=("arterial2" "cortical" "subcortical" "schaefer2018")

### Data Preprocessing
# Set up data paths
flywheel='/flywheel/v0'
[ -e "$flywheel" ] || mkdir "$flywheel"
code_dir='/flywheel/v0/workflows'
[ -e "$code_dir" ] || mkdir "$code_dir"
data_dir='/flywheel/v0/input'
[ -e "$data_dir" ] || mkdir "$data_dir"
export_dir='/flywheel/v0/output'
[ -e "$export_dir" ] || mkdir "$export_dir"
std='/flywheel/v0/input/std'
[ -e "$std" ] || mkdir "$std"
viz='/flywheel/v0/output/viz'
[ -e "$viz" ] || mkdir "$viz"
workdir='/flywheel/v0/work'
[ -e "$workdir" ] || mkdir "$workdir"
asldir='/flywheel/v0/work/asl'
[ -e "$asldir" ] || mkdir "$asldir"
m0dir='/flywheel/v0/work/m0'
[ -e "$m0dir" ] || mkdir "$m0dir"
stats='/flywheel/v0/output/stats'
[ -e "$stats" ] || mkdir "$stats"
meta_file="${workdir}/meta.json"

# Write the model parameters from the gear config for steps 5 and 6
jq '.config' "$ConfigJsonFile" > "$meta_file"

# Extract Flywheel metadata for the PDF (only on Flywheel, when an API key is present)
api_key=$( jq -r '.inputs.api_key.key // empty' "$ConfigJsonFile" )
if [ -n "$api_key" ]; then
	/usr/bin/python3 ${code_dir}/flywheel_context.py -dir "$workdir"
else
	echo "No Flywheel API key found, skipping metadata extraction"
fi

# Step 1: Unzip DICOMs, convert to NIfTI, extract acquisition parameters
bash ${code_dir}/step1_preproc.sh "$asl_zip" "$m0_zip" "$asldir" "$m0dir"

# Step 2: Extract first volume of the M0
/usr/bin/python3 ${code_dir}/step2_extract_volume.py --m0-dir "$m0dir"

# Step 3: Motion correction and skull-stripping
bash ${code_dir}/step3_skullstrp_reg.sh "$asldir" "$m0dir"

# Step 4 (optional): Generate T1 map from the raw M0
if [ "$generate_t1" = "true" ]; then
	m0_ref_file=$(find "$m0dir" -maxdepth 1 -type f -name "*_ref.nii.gz" | head -n 1)
	/usr/bin/python3 ${code_dir}/step4_optional_generateT1.py --m0 "$m0_ref_file" --mask "${m0dir}/mask.nii.gz" --out-dir "$m0dir"
fi

# Step 5: HASL decode
/usr/bin/python3 ${code_dir}/step5_HASL_decode.py --asl-dir "$asldir" --meta "$meta_file"

# Step 6: Model
/usr/bin/python3 ${code_dir}/step6_model.py --asl-dir "$asldir" --m0-dir "$m0dir" --meta "$meta_file" --out-dir "$export_dir"

if [ "$skip_extended" != "true" ]; then
	cbf_file="${export_dir}/CBF_estimates_no_intravas.nii.gz"
	att_file="${export_dir}/ATT_estimates_no_intravas.nii.gz"

	# Step 7: Register M0 to template and warp atlases into subject space
	bash ${code_dir}/step7_register.sh "$m0dir" "$std" "$workdir"

	# Step 8: ROI statistics for CBF and ATT
	bash ${code_dir}/step8_roi_stats.sh "$cbf_file" cbf "$workdir" "$m0dir" "$std" "$stats"
	bash ${code_dir}/step8_roi_stats.sh "$att_file" att "$workdir" "$m0dir" "$std" "$stats"

	# Step 9: AD regions and weighted rCBF
	bash ${code_dir}/step9_weighted_rcbf.sh "$stats"

	# Visualization
	# CBF: upsample to 1mm and smooth; ATT: smooth only
	flirt -in "$cbf_file" -ref "$cbf_file" \
		-applyisoxfm 1.0 -nosearch -out "${workdir}/cbf_1mm.nii.gz" -interp spline
	flirt -in "${m0dir}/mask.nii.gz" -ref "${m0dir}/mask.nii.gz" \
		-applyisoxfm 1.0 -nosearch -out "${workdir}/mask_1mm.nii.gz"
	fslmaths "${workdir}/cbf_1mm.nii.gz" -s 2 "${workdir}/s_cbf_1mm.nii.gz"
	fslmaths "$att_file" -s 2 "${workdir}/s_att.nii.gz"

	if [ -f "${m0dir}/t1.nii.gz" ]; then
		/usr/bin/python3 ${code_dir}/viz.py \
			-cbf "${workdir}/s_cbf_1mm.nii.gz" \
			-t1 "${m0dir}/t1.nii.gz" \
			-out "${viz}/" \
			-seg_folder "${workdir}/" \
			-seg "${viz_roi_list[@]}" \
			-mask "${workdir}/mask_1mm.nii.gz" \
			-att "${workdir}/s_att.nii.gz" \
			-att_mask "${m0dir}/mask.nii.gz"

		/usr/bin/python3 ${code_dir}/pdf.py \
			-viz "$viz" \
			-stats "${stats}/" \
			-out "${workdir}/" \
			-seg_folder "${workdir}/" \
			-seg "${viz_roi_list[@]}"
	else
		/usr/bin/python3 ${code_dir}/not1_viz.py \
			-cbf "${workdir}/s_cbf_1mm.nii.gz" \
			-out "${viz}/" \
			-seg_folder "${workdir}/" \
			-seg "${viz_roi_list[@]}" \
			-mask "${workdir}/mask_1mm.nii.gz" \
			-att "${workdir}/s_att.nii.gz" \
			-att_mask "${m0dir}/mask.nii.gz"

		/usr/bin/python3 ${code_dir}/not1_pdf.py \
			-viz "$viz" \
			-stats "${stats}/" \
			-out "${workdir}/" \
			-seg_folder "${workdir}/" \
			-seg "${viz_roi_list[@]}"
	fi

	/usr/bin/python3 ${code_dir}/qc.py \
		-viz "$viz" \
		-out "$workdir" \
		-seg_folder "${workdir}/" \
		-seg "${viz_roi_list[@]}"
fi

echo "Finished processing HASL data!"

## Move the reports and T1 map into the output directory
[ -f "${workdir}/output.pdf" ] && mv "${workdir}/output.pdf" "${export_dir}/"
[ -f "${workdir}/qc.pdf" ] && mv "${workdir}/qc.pdf" "${export_dir}/"
[ -f "${m0dir}/t1.nii.gz" ] && cp "${m0dir}/t1.nii.gz" "${export_dir}/"
mv "${stats}/tmp"* "${workdir}/" 2>/dev/null || true

## Determine subject ID: config > Flywheel metadata
if [ -n "$subject_id_input" ]; then
	subject_id="$subject_id_input"
elif [ -f "${workdir}/metadata.txt" ]; then
	subject_id=$(grep "^Subject:" "${workdir}/metadata.txt" | cut -d' ' -f2-)
else
	subject_id=""
fi

## Zip the output directory for easy download
## Also zip work dir so people can look at the intermediate data to troubleshoot
if [ -z "$subject_id" ]; then
	echo "Subject ID not found, using generic names"
	zip -q -r ${export_dir}/final_output.zip ${export_dir}
	zip -q -r ${export_dir}/work_dir.zip ${workdir}
else
	echo "Subject ID: $subject_id"
	for f in CBF_estimates_no_intravas.nii.gz ATT_estimates_no_intravas.nii.gz pwR_reconstructed.nii.gz t1.nii.gz output.pdf qc.pdf; do
		[ -f "${export_dir}/${f}" ] && mv "${export_dir}/${f}" "${export_dir}/${subject_id}_${f}"
	done
	zip -q -r "${export_dir}/${subject_id}_final_output.zip" "${export_dir}"
	zip -q -r "${export_dir}/${subject_id}_work_dir.zip" "${workdir}"
fi
