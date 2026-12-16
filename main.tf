# Find the default VPC
data "aws_vpc" "default" {
  default = true
}

# Automatically discover available subnets
data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }

  filter {
    name   = "state"
    values = ["available"]
  }
}

# IAM Role & Instance Profile for the EC2 Workstation
resource "aws_iam_role" "workstation" {
  name = "${local.common_tags.Name}-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = local.common_tags
}

# Broad administrator access for eksctl cluster provisioning (tighten for production)
resource "aws_iam_role_policy_attachment" "workstation_admin" {
  role       = aws_iam_role.workstation.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

resource "aws_iam_instance_profile" "workstation" {
  name = "${local.common_tags.Name}-profile"
  role = aws_iam_role.workstation.name
  tags = local.common_tags
}

# Workstation Security Group
resource "aws_security_group" "workstation" {
  name        = "${local.common_tags.Name}-sg"
  description = "eksctl workstation"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "SSH from my IP"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [local.my_ip]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = local.common_tags
}

# EC2 Workstation
resource "aws_instance" "workstation" {
  ami                         = local.ami_id
  instance_type               = "t3.micro"
  subnet_id                   = sort(data.aws_subnets.default.ids)[0]
  associate_public_ip_address = true
  iam_instance_profile        = aws_iam_instance_profile.workstation.name

  vpc_security_group_ids = [
    aws_security_group.workstation.id
  ]

  # Install AWS CLI, kubectl, and eksctl
  user_data                   = file("${path.module}/workstation.sh")
  user_data_replace_on_change = true

  root_block_device {
    volume_type = "gp3"
    volume_size = 50
    tags        = local.common_tags
  }

  tags = local.common_tags
}

# Delete EKS cluster BEFORE workstation termination
resource "terraform_data" "cluster_delete" {
  input = {
    host     = aws_instance.workstation.public_ip
    password = var.ssh_password
    eks_yaml = local.eks_yaml
    region   = var.aws_region
  }

  provisioner "remote-exec" {
    when = destroy

    inline = [
      "set -ex",
      "export AWS_DEFAULT_REGION=${self.input.region}",
      "eksctl delete cluster -f ${self.input.eks_yaml} --disable-nodegroup-eviction --wait || true",
    ]

    connection {
      type     = "ssh"
      user     = "ec2-user"
      password = self.input.password
      host     = self.input.host
      timeout  = "2m"
    }
  }
}

# Upload eks.yaml and create EKS cluster
resource "terraform_data" "cluster_create" {
  depends_on = [
    aws_iam_role_policy_attachment.workstation_admin,
    terraform_data.cluster_delete,
  ]

  triggers_replace = [
    aws_instance.workstation.id,
    filemd5("${path.module}/eks.yaml"),
  ]

  connection {
    type     = "ssh"
    user     = "ec2-user"
    password = var.ssh_password
    host     = aws_instance.workstation.public_ip
    timeout  = "2m"
  }

  provisioner "file" {
    source      = "${path.module}/eks.yaml"
    destination = local.eks_yaml
  }

  provisioner "remote-exec" {
    inline = [
      "set -euo pipefail",
      "echo 'Waiting for cloud-init user_data to finish...'",
      "sudo cloud-init status --wait > /dev/null",
      "aws configure set region ${var.aws_region}",
      "aws sts get-caller-identity",
      "eksctl version && kubectl version --client",
      "STACK_NAME=\"eksctl-${var.project}-${var.environment}-cluster\"",
      "STACK_STATUS=$(aws cloudformation describe-stacks --region ${var.aws_region} --stack-name \"$STACK_NAME\" --query 'Stacks[0].StackStatus' --output text 2>/dev/null || true)",
      "if [ \"$STACK_STATUS\" = \"DELETE_FAILED\" ]; then echo \"Deleting stuck stack $STACK_NAME...\"; aws cloudformation delete-stack --region ${var.aws_region} --stack-name \"$STACK_NAME\"; aws cloudformation wait stack-delete-complete --region ${var.aws_region} --stack-name \"$STACK_NAME\"; fi",
      "eksctl create cluster -f ${local.eks_yaml} 2>&1 | tee -a ~/cluster.log",
      "aws eks update-kubeconfig --region ${var.aws_region} --name ${var.project}-${var.environment}",
      "kubectl get nodes 2>&1 | tee -a ~/cluster.log",
    ]
  }
}