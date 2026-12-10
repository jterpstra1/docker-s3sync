#!/bin/bash

# Set sane bash defaults
set -o errexit
set -o pipefail

OPTION="$1"

ACCESS_KEY=${ACCESS_KEY}
SECRET_KEY=${SECRET_KEY}
REGION=${REGION}
S3PATH=${S3PATH}
CRON_SCHEDULE=${CRON_SCHEDULE:-0 * * * *}
S3SYNCPARAMS=${S3SYNCPARAMS}
MAX_BANDWIDTH=${MAX_BANDWIDTH}

LOCKFILE="/tmp/aws-s3.lock"
LOG="/var/log/cron.log"


if [ ! -e $LOG ]; then
  touch $LOG
fi

if [[ $OPTION = "start" ]]; then
  CRONFILE="/etc/cron.d/s3sync"
  CRONENV=""

  # Use TZ for the cron schedule and log timestamps (default: UTC)
  if [ -n "$TZ" ]; then
    if [ -f "/usr/share/zoneinfo/$TZ" ]; then
      ln -sf "/usr/share/zoneinfo/$TZ" /etc/localtime
      echo "$TZ" > /etc/timezone
    else
      echo "Unknown time zone TZ=$TZ, using UTC."
      unset TZ
    fi
  fi
  echo "Time zone: $(date +%Z) ($(date))"
  echo

  # Limit the upload speed. Stored in ~/.aws/config, so it applies to scheduled and manual runs.
  # Only the CLI's classic transfer client supports a limit.
  if [ -n "$MAX_BANDWIDTH" ]; then
    if [[ $MAX_BANDWIDTH =~ ^[1-9][0-9]*(KB|MB|GB)/s$ ]]; then
      aws configure set default.s3.preferred_transfer_client classic
      aws configure set default.s3.max_bandwidth "$MAX_BANDWIDTH"
      echo "Upload speed limit: $MAX_BANDWIDTH"
    else
      echo "Invalid MAX_BANDWIDTH=$MAX_BANDWIDTH (use for example 5MB/s or 500KB/s), uploading without a limit."
    fi
    echo
  fi

  echo "Found the following files and directores mounted under /data:"
  echo
  ls -F /data
  echo

  echo "Adding CRON schedule: $CRON_SCHEDULE"
  CRONENV="$CRONENV AWS_ACCESS_KEY_ID=$ACCESS_KEY"
  CRONENV="$CRONENV AWS_SECRET_ACCESS_KEY=$SECRET_KEY"
  CRONENV="$CRONENV AWS_DEFAULT_REGION=$REGION"
  CRONENV="$CRONENV S3PATH=$S3PATH"
  CRONENV="$CRONENV S3SYNCPARAMS=\"$S3SYNCPARAMS\""
  echo "$CRON_SCHEDULE root $CRONENV bash /run.sh backup" > $CRONFILE

  echo "Starting CRON scheduler: $(date)"
  cron
  exec tail -f $LOG 2> /dev/null

elif [[ $OPTION = "backup" ]]; then
  # Cron passes the AWS_* variables itself. A manual `docker exec ... /run.sh backup` only has the
  # container's own settings, so fall back to those.
  export AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-$ACCESS_KEY}"
  export AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-$SECRET_KEY}"
  export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-$REGION}"

  echo "Starting copy: $(date)" | tee $LOG

  # Hold a kernel lock (flock) for the whole run. The kernel drops it when this process ends,
  # however it ends - even when it's killed because the container stops mid-sync - so a
  # leftover lock file can never block later runs.
  exec 9>"$LOCKFILE"
  if ! flock -n 9; then
    echo "Another sync is still running, skipping this run." | tee -a $LOG
    exit 1
  fi

  echo "Executing aws s3 sync /data/ $S3PATH $S3SYNCPARAMS..." | tee -a $LOG
  /usr/local/bin/aws s3 sync /data/ $S3PATH $S3SYNCPARAMS 2>&1 | tee -a $LOG
  echo "Finished copy: $(date)" | tee -a $LOG

else
  echo "Unsupported option: $OPTION" | tee -a $LOG
  exit 1
fi