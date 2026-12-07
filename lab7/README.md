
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

## 4. Why a GitHub-hosted runner cannot deploy to this cluster
This is network reachability, not permissions. The kind API server listens on
127.0.0.1 inside a Docker container on my EC2 workstation: it has no public address,
no DNS name, and a security group in front of the instance. A GitHub-hosted runner is a
throwaway VM in GitHub's own network, so there is nothing for it to connect to, and no
token, secret or RBAC rule can fix that because nothing is being refused. A self-hosted
runner solves it by running *on* the workstation and polling GitHub **outbound** for
jobs. By contrast `lab7-ci.yml` is fine on `ubuntu-latest` because kubeconform only
reads files and never touches a cluster.

## 5. Self-hosted runner risk, mitigations, residual risk
**Threat:** a self-hosted runner executes whatever workflow is in the triggering commit,
on my workstation, as `ec2-user`, with the LabRole instance profile, docker group
membership and my kubeconfig. On a public repository, a workflow triggered by
`pull_request` would let anyone who forks the repo run their code on my machine.

**Mitigations I applied:**
- `lab7-deploy.yml` triggers only on `push` to `main` (plus manual `workflow_dispatch`),
  never `pull_request`. Only I can push to main. Experiment B confirms every deploy run
  was `push main`.
- Repository setting "Require approval for all external contributors" for fork PR
  workflows, as a second layer.
- The deploy uses the scoped `lab7-deployer` ServiceAccount, not the kind admin.
- The runner registration token was generated just before use and never written to the repo.
- The runner is removed (service uninstalled and deregistered) at the end of the lab.

**Residual risk:** anyone who can push to `main` (me, or anyone who steals my GitHub
credentials) still gets arbitrary code execution on the workstation as `ec2-user`, with
the LabRole instance profile and docker group membership, which is effectively root on
that machine. The mitigations reduce *who* can trigger the runner; they do not limit
*what* a triggered job can do. The control that would actually reduce this is an
ephemeral runner, or a runner on a separate throwaway machine that is not also my
workstation.

## The deployer ServiceAccount
`week10-auth-can-i.txt`: patch deployments **yes**; delete deployments **no**; get
secrets **no**; create namespaces **no**; delete nodes **no**. It is a namespaced Role,
not a ClusterRole. ConfigMaps are writable because configuration is something a deploy
legitimately changes; Secrets are not even readable, because reading Secrets means
reading every credential in the namespace. The pods still receive `APP_TOKEN` because a
`secretKeyRef` is resolved by the kubelet under its own identity, not by whoever created
the Deployment. `replicasets: get/list/watch` is there so `rollout undo` can read old
ReplicaSets.

## Why rollout status is its own step
`kubectl set image` returns success as soon as the API server accepts the edit, before a
single pod starts. `kubectl rollout status --timeout=120s` blocks until the new
ReplicaSet is available and exits non-zero if not; as its own `run:` step, that exit
code fails the job. Without it, the broken-probe deploy (`week10-deploy-red.png`) would
have reported green. In that run the new pods stayed at 0/1, the old pods kept serving
(`/healthz` still returned ok), and the job failed at exactly that step with
"timed out waiting for the condition".

I also hardened the smoke test: the first deploy failed with curl exit 52 (empty reply)
because curl ran while an old pod was terminating. Adding `--retry-all-errors` fixed it.

## Rollback
The broken readiness path (`/not-a-real-path`) left the rollout stuck. A plain
`kubectl rollout undo` went back only one revision, which still had the broken probe,
because each pipeline deploy creates two revisions (`apply` with the manifest's image,
then `set image`). I used `rollout history --revision=N` to find a good revision and
`rollout undo --to-revision`, run as the deployer identity, which restored `/healthz`
and 2/2 (`week10-rollout-undo.txt`). `rollout undo` fixes the cluster, not the
repository: `main` still contained the broken path, so the next deploy would have
reapplied it. I committed the fix (PR #30), and the following deploy was green.

## Experiments

### A. Change a ConfigMap and watch nothing happen
**Prediction:** PI expected the running pods to pick up debug immediately, since the ConfigMap changed.

**Result:** after applying `LOG_LEVEL: "debug"`, `printenv LOG_LEVEL` in the running pod
still showed `info`. After `kubectl rollout restart` it showed `debug`. `envFrom`
values are injected only when a container starts, so a deploy that changes only a
ConfigMap can report success while the running app changes nothing. I reverted to `info`.

### B. Test the trigger, not the permissions
**Prediction:** I expected only lab7-ci to run on the PR, on a GitHub-hosted runner, and lab7-deploy not to run at all until merge. Partly right: lab7-deploy never ran on a PR, but lab4-ci, lab3-ci and Midterm Practice CI also ran on every PR (no paths filter), all on GitHub-hosted runners..
**Result:** on PRs #28 to #30, only `lab7-ci` (and the other PR checks) ran, on
GitHub-hosted `ubuntu-latest` runners. `lab7-deploy` ran only after each merge;
`gh run list` shows every deploy run as `push main`. `lab7-ci` is safe on
`pull_request` because a stranger's code runs on GitHub's throwaway VM with no route to
my workstation. `lab7-deploy` on `pull_request` would run that same code on my machine.
"Require approval for all external contributors" is a second layer, because it depends
on a human clicking approve correctly; the trigger is the real control.
