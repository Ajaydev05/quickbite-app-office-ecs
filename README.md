# QuickBite — Full Stack Food Delivery App

**Stack:** React (Frontend) · Node.js/Express (Backend) · MongoDB
**Deployment:** Docker · docker-compose (local) · Amazon ECR + ECS Fargate (production) · Jenkins (auto version replace)

---

## Architecture

```
Internet
   ↓
ALB (public)
   ↓
[Frontend — ECS/Fargate]  (React + Nginx, port 80)
   ↓  /api → internal service discovery DNS
[Backend  — ECS/Fargate]  (Node.js, port 5000)
   ↓  mongodb://mongodb.quickbite.local:27017
[MongoDB  — ECS/Fargate]  (mongo:7 official image, port 27017, EFS volume)

All 3 services run inside the same VPC, wired together with
ECS Service Connect (or AWS Cloud Map) for internal DNS.
```

Locally, the same three containers run via **docker-compose** — no AWS
account needed for day-to-day development.

---

## Project Structure

```
QuickBite_Fixed/
├── frontend/                        # React app (Nginx, port 80)
│   ├── Dockerfile
│   ├── nginx.conf                   # proxies /api → backend-service:5000
│   └── src/
├── backend/                         # Node.js/Express API (port 5000)
│   ├── Dockerfile
│   ├── package.json
│   ├── .env.example
│   └── src/
│       ├── server.js                # builds MongoDB URI from env vars
│       ├── models/                  # User, Restaurant, MenuItem, Order, Cart, Review
│       ├── routes/                  # auth, users, restaurants, menu, cart, orders, reviews, admin
│       ├── controllers/             # admin, user, restaurant
│       └── middleware/              # auth (JWT), role guard
├── ecs/
│   ├── backend-service-taskdef.json # ECS Fargate task definition (backend)
│   ├── frontend-taskdef.json        # ECS Fargate task definition (frontend)
│   ├── deploy.sh                    # build + push to ECR + roll ECS (manual/local use)
│   └── update-service.sh            # register new task def + roll ECS (used by Jenkins)
├── docker-compose.yml                # local dev: mongodb + backend-service + frontend
├── .env.example                       # variables consumed by docker-compose.yml
├── Jenkinsfile                       # triggered by GitHub webhook — build, push, deploy
├── .gitignore
└── README.md
```

---

## Local Development (docker-compose)

```bash
cp .env.example .env        # adjust secrets/ports as needed
docker compose up --build
```

- Frontend: http://localhost:3000
- Backend:  http://localhost:5000/api
- MongoDB:  localhost:27017

To run services individually without Docker:

```bash
# Backend
cd backend
cp .env.example .env        # set MONGODB_URI=mongodb://localhost:27017/quickbite
npm install
npm run dev                 # runs on http://localhost:5000

# Frontend
cd frontend
npm install
npm start                   # runs on http://localhost:3000
```

---

## Phase 1 — EC2 Setup (One-Time, for the Jenkins build box)

```bash
# Docker
sudo apt update && sudo apt install -y docker.io
sudo systemctl enable docker && sudo systemctl start docker
sudo usermod -aG docker $USER && newgrp docker

# Jenkins
sudo apt install -y default-jdk
curl -fsSL https://pkg.jenkins.io/debian/jenkins.io-2023.key | sudo tee /usr/share/keyrings/jenkins-keyring.asc > /dev/null
echo deb [signed-by=/usr/share/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian binary/ | sudo tee /etc/apt/sources.list.d/jenkins.list
sudo apt update && sudo apt install -y jenkins
sudo systemctl enable jenkins && sudo systemctl start jenkins

# AWS CLI + jq (used by ecs/deploy.sh and ecs/update-service.sh)
sudo apt install -y awscli jq
aws configure   # enter IAM key, secret, region (e.g. ap-south-1)
```

Open EC2 Security Group ports: **8080** (Jenkins), **80**, **443**.

---

## Phase 2 — Store Secrets in AWS SSM Parameter Store

```bash
aws ssm put-parameter \
  --name /quickbite/production/MONGO_USERNAME \
  --value "quickbite_user" --type SecureString

aws ssm put-parameter \
  --name /quickbite/production/MONGO_PASSWORD \
  --value "StrongPassword123" --type SecureString

aws ssm put-parameter \
  --name /quickbite/production/JWT_SECRET \
  --value "your-very-strong-jwt-secret" --type SecureString
```

These are referenced from `ecs/backend-service-taskdef.json` under `secrets`.

---

## Phase 3 — Initial AWS Setup (Manual, One-Time)

```bash
# 1. Create ECR repositories
aws ecr create-repository --repository-name quickbite-backend
aws ecr create-repository --repository-name quickbite-frontend

# 2. Create an ECS cluster (Fargate)
aws ecs create-cluster --cluster-name quickbite-cluster

# 3. Create a Cloud Map namespace for internal service discovery
#    (gives you mongodb.quickbite.local / backend-service.quickbite.local)
aws servicediscovery create-private-dns-namespace \
  --name quickbite.local --vpc <your-vpc-id>

# 4. Build + push the first images
export AWS_REGION=ap-south-1
export AWS_ACCOUNT_ID=<your-account-id>
./ecs/deploy.sh v1

# 5. Register the ECS services (one-time), pointing each at:
#    - the task definition registered by deploy.sh
#    - a target group behind your ALB (frontend only)
#    - the Cloud Map service for internal DNS
#    This is most easily done once via the ECS Console (Create Service),
#    or with `aws ecs create-service` — see AWS docs for the full flag set.
```

The ALB's DNS name (from the frontend service's target group) is your live
frontend URL.

---

## Phase 4 — GitHub Webhook + Jenkins (One-Time)

1. Open Jenkins at `http://<EC2-IP>:8080`
2. Create **Pipeline** job → Source: GitHub repo → Script path: `Jenkinsfile`
3. Update `Jenkinsfile`: set your `AWS_ACCOUNT_ID` and `AWS_REGION`
4. In **GitHub → Settings → Webhooks → Add webhook:**
   - Payload URL: `http://<EC2-IP>:8080/github-webhook/`
   - Content type: `application/json`
   - Trigger: **Just the push event**

---

## Phase 5 — Every Code Push (Auto Version Replace)

```
Developer git push
      ↓
GitHub Webhook → Jenkins (EC2)
      ↓
docker build frontend + backend → push to ECR
      ↓
ecs/update-service.sh registers a new task-def revision per service
      ↓
aws ecs update-service --force-new-deployment
      ↓
ECS rolling update — old version replaced, zero downtime
```

> Jenkins is used **only for version replacement** — not for initial setup.

MongoDB is never rebuilt/redeployed by Jenkins — it's a one-time setup step
using the official `mongo:7` image.
