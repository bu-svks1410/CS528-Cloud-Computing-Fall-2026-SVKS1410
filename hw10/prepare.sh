set -euo pipefail
umask 077
test -f terraform.tfvars || cp terraform.tfvars.example terraform.tfvars
project=$(awk -F'"' '/^project / {print $2}' terraform.tfvars)
bucket=$(awk -F'"' '/^input_bucket / {print $2}' terraform.tfvars)
test -n "$project"
active=$(gcloud config get-value project)
printf 'Active project %s\nExpected project %s\n' "$active" "$project"
if [[ $active != "$project" ]]; then
  echo 'Project mismatch. Check the selected project and terraform.tfvars.'
  exit 1
fi
gcloud storage ls "gs://$bucket/data/0.html" "gs://$bucket/data/11999.html"
echo '1c4f429609445da8d31270c36f23732b2c81b449639b2efefb7a777f1213bcc6  client/http-client' | sha256sum -c -
terraform version
terraform init
terraform fmt -check
terraform validate
