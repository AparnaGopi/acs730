# Deploying a Web Server Two Ways: Terraform with Ansible vs a Packer Golden AMI
 
## 1. Introduction
 
This report describes two ways of setting up the same web server on AWS (`us-east-1`) and compares them.
 
- **Terraform and Ansible (configure after boot):** Terraform creates two `t3.micro` Amazon Linux 2023 instances, then Ansible configures the web server on them.
- **Packer golden AMI (configure before boot):** Packer runs the same Ansible playbook on a temporary instance and saves the result as a machine image.
 
The web server is Python's built-in `http.server`, run as a systemd service on port 80. The main difference between the approaches is *when* the configuration work happens: after every launch, or once when the image is built.
 
## 2. Connection Method: AWS Systems Manager (SSM)
 
In the deployment pipeline, Ansible connects to the instances through SSM using the `amazon.aws.aws_ssm` connection plugin.
 
- **No open port 22.** The security group allows inbound traffic on port 80 only. The SSM agent makes an outbound connection from the instance.
- **No stored SSH key.** There is no long-lived private key to share, rotate or save in GitHub, so there is no key to leak.
- **Access is controlled by AWS permissions.** The instances use the `LabInstanceProfile` instance profile, which lets the SSM agent register.
 
The trade-off is extra setup: the Session Manager plugin must be installed on the GitHub runner, and the connection plugin needs an S3 bucket in the same region to transfer files. I used the bucket that also holds the Terraform state.
 
The Packer build is different: it connects over SSH using a temporary key pair and a temporary security group that allows port 22 only from the build machine's IP address. Packer deletes both when the build finishes.
 
## 3. Dynamic Inventory
 
Ansible finds the instances with the `amazon.aws.aws_ec2` plugin, so there is no manual host list.
 
```yaml
# ansible/inventory/a2.aws_ec2.yml
plugin: amazon.aws.aws_ec2
regions:
  - us-east-1
filters:
  "tag:Lab": assignment2
  instance-state-name: running
hostnames:
  - instance-id
keyed_groups:
  - key: tags.Role
    prefix: role
    separator: "_"
```
 
The plugin selects running instances tagged `Lab=assignment2`. Their `Role=web` tag places them in the group `role_web`, and `group_vars/role_web.yml` applies the SSM connection settings to that group. Hosts are named by instance ID because that is what Session Manager connects to.
 
Inventory graph:
 
```text
@all:
  |--@ungrouped:
  |--@aws_ec2:
  |  |--i-06b378673460a3511
  |  |--i-06d484ba2f5c35dc2
  |--@role_web:
  |  |--i-06b378673460a3511
  |  |--i-06d484ba2f5c35dc2
```
 
## 4. Role
 
The `webserver` role holds all the server configuration.
 
**Tasks**, in order:
 
1. Install `python3` and `rsync` with `dnf`.
2. Create the unprivileged system account `acs730web`, with no login shell.
3. Create the application directory `/opt/acs730-web`.
4. Render the landing page from a template.
5. Install the systemd unit from a template.
6. Enable the service and make sure it is running.
 
**Defaults** can be overridden without editing the tasks:
 
| Variable | Default value |
|---|---|
| `app_user` | `acs730web` |
| `app_dir` | `/opt/acs730-web` |
| `app_port` | `80` |
| `site_title` | `ACS730 Assignment 2` |
| `build_tag` | `ansible-converge` (Packer overrides it with `golden-ami`) |
 
**Handler:** `Restart acs730-web` reloads systemd and restarts the service. It is notified only by the systemd unit task, so it runs only when the unit file changes. A change to the landing page does not need a restart.
 
**Templates:**
 
- `index.html.j2` builds the landing page, showing the title, the Linux distribution and version, the service account, the port and the build tag.
- `acs730-web.service.j2` defines the service. It runs as the unprivileged account, uses `CAP_NET_BIND_SERVICE` to listen on port 80, applies hardening settings and restarts on failure.
 
## 5. Idempotency
 
Running the playbook again should change nothing if the servers are already in the desired state.
 
**Run 1**
 
```text
i-06b378673460a3511 : ok=8  changed=6  unreachable=0  failed=0
i-06d484ba2f5c35dc2 : ok=8  changed=6  unreachable=0  failed=0
```
 
**Run 2**
 
```text
i-06b378673460a3511 : ok=7  changed=0  unreachable=0  failed=0
i-06d484ba2f5c35dc2 : ok=7  changed=0  unreachable=0  failed=0
```
 
The six changes in run 1 were the service account, the application directory, the landing page, the systemd unit, enabling and starting the service, and the handler restart. The package task reported `ok` because the packages were already present.
 
In run 2 every task reported `ok`. The unit file had not changed, so the handler did not run, which is why `ok` fell from 8 to 7. This works because the `dnf`, `user`, `file`, `template` and `systemd` modules compare the current state with the requested state before changing anything.
 
## 6. Pipeline
 
The GitHub Actions workflow `assignment2.yml` does the following:
 
1. Check out the repository.
2. Install Ansible, the AWS collections, boto3 and the Session Manager plugin.
3. Configure AWS credentials from GitHub secrets (access key, secret key and session token).
4. Run `terraform init` and `terraform plan`. State is stored in S3 with a lock file.
5. Run `terraform apply`.
6. Wait for SSM, then run the playbook against `role_web`.
 
A push to the assignment folder runs the plan only. Apply and Ansible run only when the workflow is started manually with the `apply` box ticked, which avoids creating costly infrastructure on every push.
 
Terraform can finish before the SSM agent has registered, so the workflow retries an Ansible ping up to 30 times, 10 seconds apart:
 
```bash
for i in $(seq 1 30); do
  ansible -i inventory/ role_web -m ansible.builtin.ping && break
  echo "waiting for the SSM agent to register ($i/30)"; sleep 10
done
ansible-playbook -i inventory/ site.yml -l role_web
```
 
**[INSERT: screenshot of a successful workflow run with apply ticked]**
 
## 7. Golden AMI
 
The Packer template `web.pkr.hcl`:
 
1. Selects the most recent matching Amazon Linux 2023 base image.
2. Launches a temporary instance.
3. Runs the same `site.yml` playbook and `webserver` role, with `build_tag=golden-ami`.
4. Adds an extra page, `baked.html`, to show that content was built into the image.
5. Creates and tags the AMI, terminates the temporary instance and records the result in a manifest.
 
The build produced **`ami-04d680f36d42ce35c`** in `us-east-1` and took **3 minutes 28 seconds (208 s)**.
 
Reusing the role means the configuration is written only once. The cost is that any change to the baked content, including a security patch, needs a new image and new instances.
 
## 8. Boot-Time Comparison
 
| Approach | Time until the web page answered |
|---|---|
| Terraform and Ansible flow | 233 s |
| Golden AMI | 28 s |
 
The golden AMI was **205 s faster**, about **8.3 times** as fast, a reduction of about **88%**.
 
The script `boot-to-ready.sh` polls the server over HTTP every 2 seconds until it answers, and reports the time since a start timestamp, intended to be the moment the instance is requested. The Ansible figure therefore covers waiting and configuration after launch, while the golden image already contains the finished setup. The 28 s excludes the 208 s Packer build. The saved evidence holds one measurement for each approach, so the figures should be read as indicative.
 
## 9. Comparison Write-up
 
### The cost of building the image
 
The build (208 s) costs about as much time as one launch saves (205 s). For a single launch, building and then booting takes 236 s, close to the 233 s of the Ansible flow. For two launches one after the other, it takes 264 s against 466 s. The golden AMI therefore saves total time from the second launch of the same image. If instances launch in parallel and the image is rebuilt for every release, there is little or no saving in waiting time.
 
### A team deploying dozens of times a day: golden AMI
 
I would recommend the golden AMI, provided that images are reused or deployments are separated from image builds. A team at this pace launches instances often, through releases to several environments, scaling and rollbacks. If one image served 30 launches in sequence, the total time would be about 17 minutes including the build, compared with about 117 minutes using the Ansible flow.
 
Consistency matters too. Every instance starts from the same tested image, and rolling back means launching the previous one. A fast-moving team should keep slow-changing parts (operating system, runtime, service setup) in the image and consider delivering frequently changing application files separately. It must also automate image builds and delete old AMIs and their snapshots, since deregistering an AMI does not remove its snapshot.
 
### A team deploying monthly: Terraform and Ansible
 
I would recommend Terraform and Ansible. Waiting an extra 205 s once a month adds up to about 41 minutes a year, which hardly justifies maintaining an image pipeline and cleaning up old images.
 
Changes are simple: edit the role and run the pipeline. On existing servers, only what differs is changed, and the same playbook can be run between releases to correct drift in the settings it manages. The weaknesses are slower startup for new instances, dependence on SSM and package repositories at deployment time, and the possibility that servers built at different times differ, because the base image and package versions are not pinned.
 
### When the answer would change
 
Release frequency is not the only factor. A monthly team that must scale out quickly during traffic spikes would benefit from the 28 s startup. A team that changes configuration far more often than it launches instances would be better served by Ansible.
 
| Factor | Terraform and Ansible | Golden AMI |
|---|---|---|
| Measured time to ready | 233 s | 28 s, after a 208 s build |
| Applying a change | Update in place | Rebuild and replace |
| Consistency | Can vary over time | Same starting image |
| Extra upkeep | SSM setup, drift checks | Image builds and cleanup |
| Best fit | Infrequent changes to long-running servers | Frequent launches and fast scaling |
 
## 10. Conclusion
 
I learned how to provision servers with Terraform, find them with a tag-based dynamic inventory, configure them with an idempotent role over SSM, automate the process in GitHub Actions and reuse the same role in a Packer build.
 
The main trade-off is **ease of change against startup speed and consistency**. Ansible makes it easy to update running servers but repeats the work on every new instance (233 s). The golden AMI starts much faster (28 s), but that speed is paid for with a 208 s build and a new image for every baked-in change. The better choice depends on how many times each image is launched, how often it must be rebuilt and how quickly new instances must be ready.
 

