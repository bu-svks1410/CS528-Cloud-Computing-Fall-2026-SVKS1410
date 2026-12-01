set -euo pipefail
: "${PROJECT_ID:?Export PROJECT_ID before continuing}"
: "${BUCKET_NAME:?Export BUCKET_NAME before continuing}"
ZONE=${ZONE:-us-central1-a}
REGION=${ZONE%-*}
CLUSTER=hw9-cluster
VM=hw9-tools
TOPIC=hw9-forbidden
SUB=hw9-forbidden-sub
REPO=hw9-images
NODE_SA="hw9-node@$PROJECT_ID.iam.gserviceaccount.com"
SUB_SA="hw9-subscriber@$PROJECT_ID.iam.gserviceaccount.com"
gc() { gcloud "$@" --project="$PROJECT_ID"; }
remote() { gc compute ssh "$VM" --zone="$ZONE" --tunnel-through-iap --command="$1"; }
