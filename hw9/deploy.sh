#!/usr/bin/env bash
cd "$(dirname "$0")"
source settings.sh
gc services enable compute.googleapis.com container.googleapis.com artifactregistry.googleapis.com pubsub.googleapis.com logging.googleapis.com iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com iap.googleapis.com storage.googleapis.com
gc storage objects describe "gs://$BUCKET_NAME/data/0.html" --format='value(name)'
gc compute networks describe default --format='value(name)'
NUMBER=$(gc projects describe "$PROJECT_ID" --format='value(projectNumber)')
WORKLOAD="principal://iam.googleapis.com/projects/$NUMBER/locations/global/workloadIdentityPools/$PROJECT_ID.svc.id.goog/subject/ns/hw9/sa/http-server"

for role in node subscriber; do
    name="hw9-$role"
    gc iam service-accounts describe "$name@$PROJECT_ID.iam.gserviceaccount.com" >/dev/null 2>&1 || gc iam service-accounts create "$name"
done
gc projects add-iam-policy-binding "$PROJECT_ID" --member="serviceAccount:$NODE_SA" --role=roles/container.defaultNodeServiceAccount --condition=None >/dev/null
gc artifacts repositories describe "$REPO" --location="$REGION" >/dev/null 2>&1 || gc artifacts repositories create "$REPO" --repository-format=docker --location="$REGION"
gc artifacts repositories add-iam-policy-binding "$REPO" --location="$REGION" --member="serviceAccount:$NODE_SA" --role=roles/artifactregistry.reader >/dev/null
gc pubsub topics describe "$TOPIC" >/dev/null 2>&1 || gc pubsub topics create "$TOPIC"
gc pubsub subscriptions describe "$SUB" >/dev/null 2>&1 || gc pubsub subscriptions create "$SUB" --topic="$TOPIC"
gc pubsub subscriptions add-iam-policy-binding "$SUB" --member="serviceAccount:$SUB_SA" --role=roles/pubsub.subscriber >/dev/null
gc storage buckets add-iam-policy-binding "gs://$BUCKET_NAME" --member="serviceAccount:$SUB_SA" --role=roles/storage.objectUser --condition="expression=resource.name.startsWith('projects/_/buckets/$BUCKET_NAME/objects/hw9-logs/'),title=HW9SubscriberLog" >/dev/null

gc container clusters describe "$CLUSTER" --zone="$ZONE" >/dev/null 2>&1 || gc container clusters create "$CLUSTER" --zone="$ZONE" --num-nodes=1 --machine-type=e2-standard-2 --disk-type=pd-balanced --disk-size=30 --service-account="$NODE_SA" --scopes=cloud-platform --workload-pool="$PROJECT_ID.svc.id.goog" --release-channel=regular
gc container clusters get-credentials "$CLUSTER" --zone="$ZONE"
gc storage buckets add-iam-policy-binding "gs://$BUCKET_NAME" --member="$WORKLOAD" --role=roles/storage.objectViewer --condition="expression=resource.name.startsWith('projects/_/buckets/$BUCKET_NAME/objects/data/'),title=HW9ServerData" >/dev/null
gc pubsub topics add-iam-policy-binding "$TOPIC" --member="$WORKLOAD" --role=roles/pubsub.publisher >/dev/null
gc projects add-iam-policy-binding "$PROJECT_ID" --member="$WORKLOAD" --role=roles/logging.logWriter --condition=None >/dev/null

HOST="$REGION-docker.pkg.dev"
IMAGE="$HOST/$PROJECT_ID/$REPO/server:$(date -u +%Y%m%d%H%M%S)"
gcloud auth configure-docker "$HOST" --quiet
docker build --platform linux/amd64 -t "$IMAGE" server
docker push "$IMAGE"
kubectl create namespace hw9 --dry-run=client -o json | kubectl apply -f -
k() { kubectl -n hw9 "$@"; }
k create serviceaccount http-server --dry-run=client -o json | k apply -f -
k create deployment web --image="$IMAGE" --port=8080 --dry-run=client -o json |
    jq --arg project "$PROJECT_ID" --arg bucket "$BUCKET_NAME" --arg topic "$TOPIC" '
    .spec.template.spec.serviceAccountName = "http-server" |
    .spec.template.spec.containers[0].env = [
        {name:"PROJECT_ID",value:$project},
        {name:"BUCKET_NAME",value:$bucket},
        {name:"TOPIC_ID",value:$topic}] |
    .spec.template.spec.containers[0].readinessProbe = {tcpSocket:{port:8080},periodSeconds:5}' |
    k apply -f -
k rollout status deployment/web --timeout=10m
k expose deployment web --name=web --type=LoadBalancer --port=8080 --target-port=8080 --dry-run=client -o json | k apply -f -
gc compute firewall-rules describe hw9-iap-ssh >/dev/null 2>&1 || gc compute firewall-rules create hw9-iap-ssh --network=default --allow=tcp:22 --source-ranges=35.235.240.0/20 --target-tags=hw9-tools
gc compute instances describe "$VM" --zone="$ZONE" >/dev/null 2>&1 || gc compute instances create "$VM" --zone="$ZONE" --machine-type=e2-small --image-family=ubuntu-2404-lts-amd64 --image-project=ubuntu-os-cloud --boot-disk-size=15GB --tags=hw9-tools --service-account="$SUB_SA" --scopes=cloud-platform
for attempt in {1..30}; do
    if remote 'true'; then break; fi
    sleep 5
done
gc compute scp subscriber/subscriber.py subscriber/requirements.txt client/http-client install-vm.sh "$VM:~/" --zone="$ZONE" --tunnel-through-iap
remote "sudo bash install-vm.sh '$PROJECT_ID' '$BUCKET_NAME' '$SUB' && chmod +x http-client"
k wait --for=jsonpath='{.status.loadBalancer.ingress[0].ip}' service/web --timeout=10m
IP=$(k get service web -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
curl --retry 20 --retry-all-errors --retry-delay 5 --connect-timeout 5 --max-time 45 -fsS -o /dev/null "http://$IP:8080/data/0.html"
echo "Ready: http://$IP:8080/data/0.html"
