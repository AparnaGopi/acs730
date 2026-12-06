# Lab 7 — Kubernetes on kind, and CI/CD to it

## 1. Tool versions
This lab uses **kubectl v1.31.1**, **kind v0.24.0** and **kubeconform v0.8.0**
(installed by `./scripts/install-lab-tools.sh lab7`). They are pinned because an
unpinned kubectl against a kind node image built for a different minor version
produces version-skew warnings and eventually API calls that do not exist, and an
unpinned kubeconform can change what `-strict` means between my workstation and CI.
Pinning makes "it worked for me" reproducible.

## 2. Why kind on EC2 and not EKS
This is a cost decision, not a permissions wall: **`eks:CreateCluster` is permitted**
in the Learner Lab account. An EKS control plane costs **$0.10 per hour** on standard
support, about **$73 per month** (0.10 × 730 h), billed whether or not anything is
deployed and before any worker nodes. The whole term's budget is **$50**, so one EKS
cluster left running for a month would cost more than the entire budget. kind runs the
control plane and nodes as Docker containers on the workstation I am already paying for,
so it adds **$0** of AWS resources. The trade-off is that the cluster is destroyed on
every stop/start, which `scripts/create-cluster.sh` handles.

## 3. Label selectors
A label selector is how Kubernetes objects find each other. The Deployment's
`selector.matchLabels` (`app: acs730-lab4`) is how it recognises which pods it owns, and
it must equal `template.metadata.labels`. The Service's `selector` is a separate,
independent match that decides which pod IPs go into its Endpoints. It is not inherited
from the Deployment. If the Deployment selector does not match, it keeps creating pods it
never counts as its own. If only the Service selector is wrong, everything looks
healthy but `kubectl get endpoints` shows `<none>` and curl hangs.

## Rebuilding from nothing
`lab7/scripts/create-cluster.sh [tag]` deletes any old `acs730` cluster, creates a new
one from `lab7/kind-cluster.yaml` (which maps NodePort 30080 to 127.0.0.1:30080), builds
and `kind load`s `acs730-lab4:<tag>`, applies `namespace.yaml` **on its own first**, then
the rest of `lab7/k8s/`, and waits for the rollout. The Namespace goes first because
`kubectl apply -f lab7/k8s/` sends files in filename order, so `configmap.yaml` and
`deployment.yaml` would arrive before the namespace exists and fail with
`namespaces "lab7" not found`.

## Image tag and kind load
The image is tagged `v1`, not `latest`. `latest` is not a version, so "which code is
running" has no answer and a rollback has nothing to return to. It would also flip
`imagePullPolicy` to `Always`. Before `kind load docker-image`, the pods sat in
`ErrImagePull` / `ImagePullBackOff`: the kind node is a separate container with its own
containerd image store, not my Docker daemon, and there is no registry to pull from.

## NodePort, not LoadBalancer
The Service is `NodePort 30080`, which the kind config maps to the workstation. On kind,
`type: LoadBalancer` has no cloud provider to answer it, so EXTERNAL-IP stays `<pending>`
forever with no error.

## Scaling
`week09-scaling.txt` shows the Deployment at **2/2** before and **4/4** after
`kubectl scale --replicas=4`. Only two new pods were created; the existing two kept
serving. Deleting all pods did not leave zero: the ReplicaSet replaced them within
seconds because the declared state still said 4. I then scaled back to 2.

<!-- Week 10 answers (4 and 5) added in Part 2 -->

## Experiments
<!-- two write-ups: predict / run / explain -->
