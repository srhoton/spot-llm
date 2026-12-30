# spot-llm

Spot deploy for LLMs.

Runs NemoChonk Nano 95B or Muse Glimmer 1.5 30B (Unsloth 8-bit) with llama.cpp on a
g7e.2xlarge spot instance in your private subnets, reached over Tailscale. Packer builds the image, Terraform deploys it, and models live in S3.

## Before you start

You need Packer, Terraform 1.5+, the AWS CLI and its Session Manager plugin.

Check your quotas. You need at least 8 vCPUs in each: on-demand for the image build, spot to run.

    aws service-quotas list-service-quotas --service-code ec2 --region us-west-2 \
      --query "Quotas[?contains(QuotaName,'G and VT')].[QuotaName,Value]" --output table

If this account has never used spot, create its service role once (an "already exists" error is fine):

    aws iam create-service-linked-role --aws-service-name spot.amazonaws.com

## Signing in to AWS

SSO (IAM Identity Center) profiles work everywhere here. If you don't have one yet, run
`aws configure sso`. Then, before you use Packer or Terraform:

    export AWS_PROFILE=my-sso-profile
    aws sso login

You can also set the profile with `aws_profile` in `terraform.tfvars`. `build.sh` needs `AWS_PROFILE`. `llmctl` uses `AWS_PROFILE` if it's set, or else the profile Terraform was applied with, and
opens the sign-in page itself when the session has expired.

If Packer can't read your SSO profile, give it temporary keys. The parentheses keep them out of your shell:

    (eval "$(aws configure export-credentials --format env)"; unset AWS_PROFILE; ./build.sh vpc-0123456789)

## 1. Build the image

    cd packer
    ./build.sh vpc-0123456789

This tries each zone that has a subnet tagged `tier: private`. If AWS is out of g7e.2xlarge capacity in
all of them, it tries g7e.4xlarge, which needs 16 vCPUs of quota. To use another region, set `AWS_REGION`
here and `region` in `terraform.tfvars`. It connects through SSM. It runs an on-demand g7e.2xlarge while it builds. Note the AMI ID it prints.

To debug the setup first, copy `image/` to a live g7e instance and run `sudo ./setup.sh`.

## 2. Deploy

    cd ../terraform
    cp terraform.tfvars.example terraform.tfvars   # then fill it in
    terraform init
    terraform apply

Nothing starts yet, so there is no GPU charge. Check the `subnet_ids` output is what you expect.

If you see a warning about the S3 gateway endpoint, fix that before regular use. Without it, each
start pulls the model through NAT, about $2.60 for NemoChonk.

`dns` is optional. In a private zone, your tailnet needs split DNS for that zone, pointing at the VPC
resolver (the VPC's base address plus 2). In a public zone the name works without that, but anyone can
look up the private IP.

## 3. Run

    ./llmctl start
    ./llmctl logs       # watch the model download and load
    ./llmctl url        # open this from any device on your tailnet
    ./llmctl stop

The first start downloads the model from Hugging Face and saves it to S3. Later starts use S3.

## Good to know

- **Billing:** the GPU bills until you run `stop` or the schedule does. Closing your browser or client doesn't stop it.
- **Your files:** keep them in `/work`. They back up to S3 every 5 minutes, on shutdown and on a
  spot interruption notice, and come back on the next start. Everything else is lost. Files you
  delete from `/work` come back too, because deletions aren't copied to S3.
- **Access:** port 8080 is open only to the security groups or ranges you list. There is no login and
  traffic is plain HTTP inside the VPC, so use a Tailscale access rule to limit who can reach it.
- **Backup access:** `./llmctl connect` tunnels through AWS to http://localhost:8080.
- **Switching models or AMIs:** change `terraform.tfvars`, apply, then `stop` and `start`.
- **No spot capacity:** `./llmctl status` shows the error. The server already tries every zone with a private
  subnet. For more options, set `instance_types = ["g7e.2xlarge", "g7e.4xlarge"]`, which has the same GPU
  but costs more and needs 16 vCPUs of quota. Or set `use_spot = false` and apply to use on-demand.
- **Old AMIs:** each build leaves an AMI and a snapshot that bill until you delete them.
- **Teardown:** empty the S3 bucket first, or `terraform destroy` will stop there.
