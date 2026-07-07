#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────
# All-in-one convenience script for manual/local use:
# build images, push to ECR, then roll ECS services onto them.
# Usage: ./ecs/deploy.sh <image-tag>
# Requires: aws cli v2, docker, jq — and AWS_REGION / AWS_ACCOUNT_ID env vars set.
# ─────────────────────────────────────────────────────────────────
set -euo pipefail

IMAGE_TAG="${1:?Usage: ./ecs/deploy.sh <image-tag>}"
AWS_REGION="${AWS_REGION:?Set AWS_REGION env var}"
AWS_ACCOUNT_ID="${AWS_ACCOUNT_ID:?Set AWS_ACCOUNT_ID env var}"

ECR_BACKEND="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com/quickbite-backend"
ECR_FRONTEND="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com/quickbite-frontend"

echo "── Logging in to ECR ──"
aws ecr get-login-password --region "$AWS_REGION" | \
  docker login --username AWS --password-stdin "${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"

echo "── Building images ──"
docker build -t "${ECR_BACKEND}:${IMAGE_TAG}"  ./backend
docker build -t "${ECR_FRONTEND}:${IMAGE_TAG}" --build-arg REACT_APP_API_URL="${REACT_APP_API_URL:-/api}" ./frontend

echo "── Pushing images ──"
docker push "${ECR_BACKEND}:${IMAGE_TAG}"
docker push "${ECR_FRONTEND}:${IMAGE_TAG}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
"$SCRIPT_DIR/update-service.sh" "$IMAGE_TAG"
