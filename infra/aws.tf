# ---------- Site B (Stockholm): EKS, one m7i-flex.large node in public subnets ----------
# Public subnets and no NAT gateway, as with eksctl: cheaper, and the node's public IP is
# the source address Site A sees for replication traffic.
data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2) # EKS needs 2 AZs
}

resource "aws_vpc" "site_b" {
  cidr_block           = "10.20.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "site-b" }
}

resource "aws_internet_gateway" "site_b" {
  vpc_id = aws_vpc.site_b.id
}

resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.site_b.id
  cidr_block              = cidrsubnet(aws_vpc.site_b.cidr_block, 4, count.index)
  availability_zone       = local.azs[count.index]
  map_public_ip_on_launch = true
  tags = {
    Name                     = "site-b-public-${count.index}"
    "kubernetes.io/role/elb" = "1"
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.site_b.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.site_b.id
  }
}

resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# ---- IAM roles for the control plane and the node ----
data "aws_iam_policy_document" "eks_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "node_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "cluster" {
  name               = "site-b-cluster"
  assume_role_policy = data.aws_iam_policy_document.eks_assume.json
}

resource "aws_iam_role_policy_attachment" "cluster" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

resource "aws_iam_role" "node" {
  name               = "site-b-node"
  assume_role_policy = data.aws_iam_policy_document.node_assume.json
}

resource "aws_iam_role_policy_attachment" "node" {
  for_each = toset([
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
  ])
  role       = aws_iam_role.node.name
  policy_arn = each.value
}

# ---- Cluster and node group ----
resource "aws_eks_cluster" "site_b" {
  name     = "site-b"
  version  = var.eks_version
  role_arn = aws_iam_role.cluster.arn

  vpc_config {
    subnet_ids              = aws_subnet.public[*].id
    endpoint_public_access  = true
    endpoint_private_access = false
  }

  # The identity that runs `tofu apply` gets cluster-admin, as with eksctl.
  access_config {
    authentication_mode                         = "API_AND_CONFIG_MAP"
    bootstrap_cluster_creator_admin_permissions = true
  }

  depends_on = [aws_iam_role_policy_attachment.cluster]
}

resource "aws_eks_node_group" "site_b" {
  cluster_name    = aws_eks_cluster.site_b.name
  node_group_name = "ng"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = aws_subnet.public[*].id
  instance_types  = [var.eks_instance_type]
  ami_type        = "AL2023_x86_64_STANDARD"
  disk_size       = 20

  scaling_config {
    desired_size = 1
    min_size     = 1
    max_size     = 1
  }

  depends_on = [aws_iam_role_policy_attachment.node, aws_route_table_association.public]
}

# The EBS CSI driver gets its own role through EKS Pod Identity. Pods cannot use the
# node's role: EKS nodes block pods from the instance metadata service (hop limit),
# so the driver failed with "no EC2 IMDS role found". eksctl solved the same problem
# with IRSA; Pod Identity is the simpler, current equivalent.
resource "aws_eks_addon" "pod_identity" {
  cluster_name = aws_eks_cluster.site_b.name
  addon_name   = "eks-pod-identity-agent"
  depends_on   = [aws_eks_node_group.site_b]
}

data "aws_iam_policy_document" "pods_assume" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ebs_csi" {
  name               = "site-b-ebs-csi"
  assume_role_policy = data.aws_iam_policy_document.pods_assume.json
}

resource "aws_iam_role_policy_attachment" "ebs_csi" {
  role       = aws_iam_role.ebs_csi.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}

resource "aws_eks_addon" "ebs_csi" {
  cluster_name = aws_eks_cluster.site_b.name
  addon_name   = "aws-ebs-csi-driver" # without it, database volumes stay Pending

  pod_identity_association {
    role_arn        = aws_iam_role.ebs_csi.arn
    service_account = "ebs-csi-controller-sa"
  }

  depends_on = [aws_eks_addon.pod_identity, aws_iam_role_policy_attachment.ebs_csi]
}

# The client path bypasses the AWS load balancer (see B.7): the router and Prometheus
# reach Site B at the node's public IP and NodePort, from the control VM only.
resource "aws_security_group_rule" "nodeport_from_control" {
  type              = "ingress"
  description       = "NodePorts from the control VM"
  from_port         = 30000
  to_port           = 32767
  protocol          = "tcp"
  cidr_blocks       = ["${google_compute_address.control.address}/32"]
  security_group_id = aws_eks_cluster.site_b.vpc_config[0].cluster_security_group_id
}
