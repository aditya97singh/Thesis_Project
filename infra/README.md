# Infrastructure as code (OpenTofu)

Creates the cloud resources that `clusters/*.sh` create with gcloud and eksctl:
the control VM (with its static IP and SSH firewall rule), Site A (GKE) and Site B
(EKS, with its VPC, IAM roles, node group, EBS CSI add-on and the NodePort rule for
the control VM). Everything inside the clusters is still created by scripts 01-60.

## 1. Test locally against Floci (no accounts, no cost)

    brew install opentofu  #in my case macbook so using brew package manager
    # Floci routes GKE calls by host name; make container.localhost resolve locally:
    grep -q container.localhost /etc/hosts || echo "127.0.0.1 container.localhost" | sudo tee -a /etc/hosts
    docker compose -f floci/compose.yaml up -d
    export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test
    tofu init
    tofu workspace new floci            # separate state from the cloud
    tofu validate
    tofu plan  -var-file=floci.tfvars
    tofu apply -var-file=floci.tfvars
    tofu state list                      # what OpenTofu now manages
    tofu plan  -var-file=floci.tfvars    # should say: No changes
    ./destroy.sh floci.tfvars
    docker compose -f floci/compose.yaml down

## 2. Cloud

    tofu workspace select default
    cp cloud.tfvars.example cloud.tfvars   # fill in the project and your IP
    tofu plan  -var-file=cloud.tfvars
    tofu apply -var-file=cloud.tfvars
    ./destroy.sh                           # when finished

