# QuickBite — All Commands to Run (In Order)

> Run everything from your EC2 terminal unless stated otherwise.
> Replace `123456789012` with your AWS Account ID and `ap-south-1` with your region everywhere.

---

## PHASE 0 — Local Development (docker-compose, no AWS needed)

```bash
cp .env.example .env         # adjust secrets as needed
docker compose up --build

# Frontend: http://localhost:3000
# Backend:  http://localhost:5000/api
# MongoDB:  localhost:27017

# Tear down
docker compose down          # add -v to also drop the mongodb_data volume
```

---

## PHASE 1 — EC2 Setup (One-Time)

### Install Docker
```bash
sudo apt update && sudo apt install -y docker.io
sudo systemctl enable docker
sudo systemctl start docker
sudo usermod -aG docker $USER
newgrp docker
# Verify
docker --version
```

### Install AWS CLI + jq
```bash
sudo apt install -y awscli jq
aws configure
# Enter: AWS Access Key ID, Secret, Region (ap-south-1), Output format (json)
```

---

## PHASE 2 — Create ECR Repositories (One-Time)

```bash
aws ecr create-repository --repository-name quickbite-frontend --region ap-south-1
aws ecr create-repository --repository-name quickbite-backend  --region ap-south-1
```

---

## PHASE 3 — Create the ECS Cluster + Service Discovery Namespace (One-Time)

```bash
# Fargate cluster
aws ecs create-cluster --cluster-name quickbite-cluster --region ap-south-1

# Private DNS namespace so containers can reach each other by name
# (mongodb.quickbite.local, backend-service.quickbite.local)
aws servicediscovery create-private-dns-namespace \
  --name quickbite.local --vpc <your-vpc-id> --region ap-south-1
```

---

## PHASE 4 — Build + Push Images, Then Deploy (One-Time, Initial)

```bash
git clone https://github.com/<your-username>/quickbite.git
cd quickbite

export AWS_REGION=ap-south-1
export AWS_ACCOUNT_ID=123456789012

# Builds both images, pushes them to ECR, registers ECS task defs,
# and updates the ECS services (services must already exist — see Phase 5)
./ecs/deploy.sh v1
```

If you'd rather run the steps by hand:

```bash
# Login to ECR
aws ecr get-login-password --region ap-south-1 | \
  docker login --username AWS --password-stdin \
  123456789012.dkr.ecr.ap-south-1.amazonaws.com

# Build
docker build -t 123456789012.dkr.ecr.ap-south-1.amazonaws.com/quickbite-frontend:v1 ./frontend
docker build -t 123456789012.dkr.ecr.ap-south-1.amazonaws.com/quickbite-backend:v1  ./backend

# Push
docker push 123456789012.dkr.ecr.ap-south-1.amazonaws.com/quickbite-frontend:v1
docker push 123456789012.dkr.ecr.ap-south-1.amazonaws.com/quickbite-backend:v1
```

---

## PHASE 5 — Store Secrets in AWS SSM (One-Time)

```bash
aws ssm put-parameter \
  --name /quickbite/production/MONGO_USERNAME \
  --value "quickbite_user" --type SecureString --region ap-south-1

aws ssm put-parameter \
  --name /quickbite/production/MONGO_PASSWORD \
  --value "StrongPassword123" --type SecureString --region ap-south-1

aws ssm put-parameter \
  --name /quickbite/production/JWT_SECRET \
  --value "your-very-strong-jwt-secret-here" --type SecureString --region ap-south-1
```

These are referenced by `secrets` in `ecs/backend-service-taskdef.json`.

---

## PHASE 6 — Register ECS Services (One-Time)

Task definitions live in `ecs/backend-service-taskdef.json` and
`ecs/frontend-taskdef.json` (already registered by `deploy.sh` above, or
register manually with `aws ecs register-task-definition`).

Easiest path: use the **ECS Console → Cluster → Create Service** wizard for
each of the three services below, pointing each at the matching task
definition family. Key choices:

- **mongodb** — Backend Service (no load balancer), image `mongo:7`,
  attach an EFS volume for `/data/db`, register in the `quickbite.local`
  Cloud Map namespace as `mongodb`.
- **backend-service** — Backend Service (no load balancer), task def
  `quickbite-backend-service`, register in Cloud Map as `backend-service`.
- **frontend** — Service with an Application Load Balancer, task def
  `quickbite-frontend`, target group forwarding to container port 80.

Or via CLI (abbreviated — see AWS docs for the full flag set):
```bash
aws ecs create-service \
  --cluster quickbite-cluster \
  --service-name backend-service \
  --task-definition quickbite-backend-service \
  --desired-count 1 \
  --launch-type FARGATE \
  --network-configuration "awsvpcConfiguration={subnets=[<subnet-ids>],securityGroups=[<sg-id>]}" \
  --service-registries "registryArn=<cloud-map-service-arn>" \
  --region ap-south-1
```

---

## PHASE 7 — Install Jenkins on EC2 (One-Time)

```bash
# Install Java (Jenkins needs it)
sudo apt install -y default-jdk

# Add Jenkins repo and install
curl -fsSL https://pkg.jenkins.io/debian/jenkins.io-2023.key | \
  sudo tee /usr/share/keyrings/jenkins-keyring.asc > /dev/null

echo deb [signed-by=/usr/share/keyrings/jenkins-keyring.asc] \
  https://pkg.jenkins.io/debian binary/ | \
  sudo tee /etc/apt/sources.list.d/jenkins.list

sudo apt update && sudo apt install -y jenkins
sudo systemctl enable jenkins
sudo systemctl start jenkins

# Add jenkins user to docker group so Jenkins can run docker commands
sudo usermod -aG docker jenkins
sudo systemctl restart jenkins
```

> Open EC2 Security Group — allow port **8080** inbound.
> Access Jenkins at: `http://<EC2-PUBLIC-IP>:8080`

---

## PHASE 8 — GitHub Webhook Setup (One-Time)

1. Go to your GitHub repo → **Settings → Webhooks → Add webhook**
2. Set:
   - **Payload URL:** `http://<EC2-PUBLIC-IP>:8080/github-webhook/`
   - **Content type:** `application/json`
   - **Trigger:** Just the `push` event
3. In Jenkins UI:
   - Create a new **Pipeline** job
   - Source: **GitHub repo URL**
   - Script path: `Jenkinsfile`
   - Enable: **GitHub hook trigger for GITScm polling**

---

## PHASE 9 — Every Code Update (Automatic from here)

```
Developer runs:  git add . && git commit -m "update" && git push

GitHub Webhook fires → Jenkins triggered automatically

Jenkins on EC2:
  docker build new frontend image → docker push to ECR
  docker build new backend image  → docker push to ECR

ecs/update-service.sh:
  aws ecs register-task-definition   (new revision, new image tag)
  aws ecs update-service --force-new-deployment

ECS:
  Pulls new image from ECR
  Rolling update — old tasks replaced by new tasks
  Same ALB DNS name — zero downtime
```

> MongoDB is NEVER touched by Jenkins. It runs continuously on ECS.

---

## Useful ECS Commands (Anytime)

```bash
# Check status of all services
aws ecs list-services --cluster quickbite-cluster --region ap-south-1
aws ecs describe-services --cluster quickbite-cluster \
  --services frontend backend-service mongodb --region ap-south-1

# View logs (CloudWatch log groups set in the task definitions)
aws logs tail /ecs/quickbite-frontend --follow --region ap-south-1
aws logs tail /ecs/quickbite-backend-service --follow --region ap-south-1

# Get the ALB DNS name for the frontend
aws elbv2 describe-load-balancers --region ap-south-1 \
  --query "LoadBalancers[].DNSName"

# Force a redeploy of the current task definition (no image change)
aws ecs update-service --cluster quickbite-cluster \
  --service frontend --force-new-deployment --region ap-south-1
```
