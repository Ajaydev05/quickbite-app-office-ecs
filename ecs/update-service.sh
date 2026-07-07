#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────
# Registers new ECS task-definition revisions pointing at an already
# -pushed image tag, then rolls both ECS services onto them.
# Used by the Jenkinsfile after the build+push stages.
# Usage: ./ecs/update-service.sh <image-tag>
# Requires: aws cli v2, jq — and AWS_REGION / AWS_ACCOUNT_ID env vars set.
# ─────────────────────────────────────────────────────────────────
set -euo pipefail

IMAGE_TAG="${1:?Usage: ./ecs/update-service.sh <image-tag>}"
AWS_REGION="${AWS_REGION:?Set AWS_REGION env var}"
AWS_ACCOUNT_ID="${AWS_ACCOUNT_ID:?Set AWS_ACCOUNT_ID env var}"
CLUSTER="${ECS_CLUSTER:-quickbite-cluster}"

ECR_BACKEND="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com/quickbite-backend"
ECR_FRONTEND="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com/quickbite-frontend"

deploy_service () {
  local service_name="$1" taskdef_file="$2" image_uri="$3"

  echo "── Registering new task definition for ${service_name} ──"
  local rendered
  rendered=$(sed \
    -e "s|<AWS_ACCOUNT_ID>|${AWS_ACCOUNT_ID}|g" \
    -e "s|<AWS_REGION>|${AWS_REGION}|g" \
    "$taskdef_file" | jq --arg IMAGE "$image_uri" \
      '.containerDefinitions[0].image = $IMAGE')

  local new_revision
  new_revision=$(aws ecs register-task-definition \
    --region "$AWS_REGION" \
    --cli-input-json "$rendered" \
    --query 'taskDefinition.taskDefinitionArn' --output text)

  echo "── Updating ECS service ${service_name} -> ${new_revision} ──"
  aws ecs update-service \
    --region "$AWS_REGION" \
    --cluster "$CLUSTER" \
    --service "$service_name" \
    --task-definition "$new_revision" \
    --force-new-deployment > /dev/null
}

deploy_service "backend-service" "ecs/backend-service-taskdef.json" "${ECR_BACKEND}:${IMAGE_TAG}"
deploy_service "frontend"        "ecs/frontend-taskdef.json"        "${ECR_FRONTEND}:${IMAGE_TAG}"

echo "✅ Deployed ${IMAGE_TAG} — ECS is rolling out the new tasks now."
