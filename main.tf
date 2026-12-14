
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

# Workstation Security Group
resource "aws_security_group" "workstation" {
  name        = local.common_tags.Name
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

  # Automatically select an available subnet
  subnet_id                   = sort(data.aws_subnets.default.ids)[0]
  associate_public_ip_address = true

  vpc_security_group_ids = [
    aws_security_group.workstation.id
  ]

  # Install AWS CLI, kubectl and eksctl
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
  }

  provisioner "remote-exec" {
    when = destroy

    inline = [
      "eksctl delete cluster -f ${self.input.eks_yaml} --disable-nodegroup-eviction --wait",
    ]

    connection {
      type     = "ssh"
      user     = "ec2-user"
      password = self.input.password
      host     = self.input.host
    }
  }
}

# Configure AWS credentials and create EKS cluster
resource "terraform_data" "cluster_create" {
  depends_on = [terraform_data.cluster_delete]

  triggers_replace = [
    aws_instance.workstation.id,
    filemd5("${path.module}/eks.yaml"),
  ]

  connection {
    type     = "ssh"
    user     = "ec2-user"
    password = var.ssh_password
    host     = aws_instance.workstation.public_ip
  }

  provisioner "file" {
    source      = "${path.module}/eks.yaml"
    destination = local.eks_yaml
  }

  provisioner "remote-exec" {
  inline = [
    "set -e",
    "echo 'waiting for user_data (tool installation) to finish...'",
    "sudo cloud-init status --wait > /dev/null",
    "aws configure set aws_access_key_id ${local.aws_access_key}",
    "aws configure set aws_secret_access_key ${local.aws_secret_key}",
    "aws configure set region us-east-1",
    "aws sts get-caller-identity",
    "eksctl version && kubectl version --client",
    "eksctl create cluster -f ${local.eks_yaml} 2>&1 | tee -a ~/cluster.log",
    "kubectl get nodes 2>&1 | tee -a ~/cluster.log",
  ]
}