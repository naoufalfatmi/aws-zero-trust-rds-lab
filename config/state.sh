# Saves resource IDs between scripts in config/state.env, which stays out of git.
STATE_FILE="config/state.env"
touch "$STATE_FILE"
source "$STATE_FILE"
save () { sed -i "/^export $1=/d" "$STATE_FILE"; echo "export $1=\"$2\"" >> "$STATE_FILE"; export "$1"="$2"; echo "  $1=$2"; }
tagspec () { echo "ResourceType=$1,Tags=[{Key=Name,Value=$2},{Key=project,Value=zt-lab}]"; }
