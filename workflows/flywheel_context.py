import argparse
import logging
import os
from datetime import datetime
from pathlib import Path

import flywheel

# logging
logging.basicConfig(level=logging.INFO)
logger = logging.getLogger("aslscp")
logger.info("=======: ASL gear :=======")

# Directory to write metadata.txt to (pipeline work_dir; pdf.py reads it from there)
parser = argparse.ArgumentParser()
parser.add_argument("-dir", required=True, help="Directory to write metadata.txt to.")
args = parser.parse_args()

with flywheel.GearContext() as context:
    # Setup basic logging
    context.init_logging()
    config = context.config
    analysis_id = context.destination["id"]

    working_dir = Path(args.dir)
    working_dir.mkdir(parents=True, exist_ok=True)

    # Set workdir for compatibility
    workdir = str(working_dir)

    # Get relevant container objects
    fw = flywheel.Client(context.get_input("api_key")["key"])
    analysis_container = fw.get(analysis_id)
    project_container = fw.get(analysis_container.parents["project"])
    session_container = fw.get(analysis_container.parent["id"])
    subject_container = fw.get(session_container.parents["subject"])

    # Get subject, session, and project labels
    session_label = session_container.label
    subject_label = subject_container.label
    project_label = project_container.label

    # Get current runtime timestamp
    gear_run_datetime = datetime.now().strftime("%Y-%m-%d %H:%M:%S")

    # Extract scan date from session label
    # Expected format: ${subject label}x${scan date}x3Tx${studyname}
    scan_date = "Unknown"
    try:
        session_parts = session_label.split("x")
        if len(session_parts) >= 3:
            # Second element should be the scan date
            scan_date = session_parts[1]
            logger.info(
                f"Extracted scan date: {scan_date} from session label: {session_label}"
            )
        else:
            logger.warning(f"Session label format unexpected: {session_label}")
            logger.warning("Expected format: subjectxScanDatex3TxStudyName")
    except (AttributeError, IndexError, TypeError) as e:
        logger.warning(
            f"Could not parse scan date from session label '{session_label}': {e}"
        )
        scan_date = "Unknown"

    # Get acquisition label: the acquisition the ASL input file belongs to
    acquisition_label = "Unknown"
    try:
        asl_input = context.get_input("dicom_asl") or {}
        asl_parent = asl_input.get("hierarchy") or {}
        if asl_parent.get("type") == "acquisition" and asl_parent.get("id"):
            acquisition_label = fw.get(asl_parent["id"]).label
            logger.info(f"ASL acquisition: {acquisition_label}")
        else:
            logger.warning(
                f"ASL input has no acquisition in its hierarchy ({asl_parent}); "
                "leaving acquisition label as Unknown"
            )
    # Flywheel SDK lookup; the label is informational only.
    except Exception as e:
        logger.warning(f"Could not determine acquisition label: {e}")
        acquisition_label = "Unknown"

    subjects = [subject_container.label]
    sessions = [session_container.label]

    # Define the output file path
    INFO_OUT = os.path.join(workdir, "metadata.txt")

    # Write metadata to text file
    try:
        with open(INFO_OUT, "w") as f:
            f.write("=== Flywheel Metadata ===\n")
            f.write(f"Project: {project_label}\n")
            f.write(f"Subject: {subject_label}\n")
            f.write(f"Session: {session_label}\n")
            f.write(f"Acquisition: {acquisition_label}\n")
            f.write(f"Analysis ID: {analysis_id}\n")
            f.write(f"Scan Date: {scan_date}\n")
            f.write(f"Gear Run Date/Time: {gear_run_datetime}\n")
            f.write("========================\n")

        logger.info(f"Metadata written to: {INFO_OUT}")

    except Exception as e:
        logger.error(f"Failed to write metadata file: {e}")
        raise
