output "instance_id" {
  value = aws_instance.this.id
}

output "public_ip" {
  description = "중지 후 다시 시작하면 바뀐다(power.sh start가 갱신). 중지 상태면 빈 값"
  value       = data.aws_instance.current.public_ip
}

output "availability_zone" {
  value = local.az
}

output "ami_id" {
  value = nonsensitive(data.aws_ssm_parameter.ubuntu.value)
}

output "ssh_private_key_path" {
  value = local.ssh_private_key_path
}

output "ssh_command" {
  value = "ssh -i ${local.ssh_private_key_path} ubuntu@${data.aws_instance.current.public_ip}"
}

output "volume_ids" {
  value = { for k, v in aws_ebs_volume.data : k => v.id }
}

# 시작·중지 후 바뀐 퍼블릭 IP를 읽기 위해 인스턴스를 다시 조회한다
data "aws_instance" "current" {
  instance_id = aws_instance.this.id
  depends_on  = [aws_ec2_instance_state.this]
}
