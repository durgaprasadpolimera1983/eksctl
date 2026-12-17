locals {
  ami_id   = data.aws_ami.joindevops.id
  my_ip    = "${chomp(data.http.my_public_ip.response_body)}/32"
  eks_yaml = "/home/ec2-user/eks.yaml"

  # Read keys for var.aws_profile from local ~/.aws/credentials
  aws_profile_block = regex("(?s)\\[${var.aws_profile}\\]([^\\[]*)", file(pathexpand("~/.aws/credentials")))[0]
  aws_access_key    = sensitive(trimspace(regex("aws_access_key_id\\s*=\\s*(\\S+)", local.aws_profile_block)[0]))
  aws_secret_key    = sensitive(trimspace(regex("aws_secret_access_key\\s*=\\s*(\\S+)", local.aws_profile_block)[0]))

  common_tags = {
    Project     = var.project
    Environment = var.environment
    Terraform   = "true"
    Name        = "${var.project}-${var.environment}-eksctl-workstation"
  }
}