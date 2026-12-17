locals {
  ami_id   = data.aws_ami.joindevops.id
  my_ip    = "${chomp(data.http.my_public_ip.response_body)}/32"
  eks_yaml = "/home/ec2-user/eks.yaml"

  common_tags = {
    Project     = var.project
    Environment = var.environment
    Terraform   = "true"
    Name        = "${var.project}-${var.environment}-eksctl-workstation"
  }
}