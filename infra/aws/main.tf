# EC2 한 대 + 데이터 EBS 8개 + 보안 그룹. 호스트 설정(포맷·마운트·Docker·.env.aws 초안)은 user-data가 첫 부팅 때 한다.
# 저장소·키트 업로드와 점검은 deploy.sh가 한다(키트는 라이선스 때문에 git·이미지에 넣지 않는다).

locals {
  prefix = "${var.name}-${var.owner}"
  # 마운트 경로는 scripts/aws-preflight.py, compose.aws.yaml과 같아야 한다.
  volumes = merge(
    {
      "bd-master" = { size = var.master_volume_gib, mount = "/srv/bigdata/master", device = "/dev/sdf" }
      "bd-obs"    = { size = var.observability_volume_gib, mount = "/srv/bigdata/observability", device = "/dev/sdg" }
    },
    { for i in range(1, 7) : "bd-w${i}" => {
      size   = var.worker_volume_gib
      mount  = "/srv/bigdata/worker-root/workers/bigdata-hbase-worker-${i}"
      device = "/dev/sd${substr("hijklm", i - 1, 1)}"
    } }
  )
  ssh_private_key_path = trimsuffix(pathexpand(var.ssh_public_key_path), ".pub")
  ssh_cidrs            = length(var.allowed_ssh_cidrs) > 0 ? var.allowed_ssh_cidrs : ["${chomp(data.http.my_ip.response_body)}/32"]
}

# Canonical이 SSM에 게시하는 최신 Ubuntu 24.04 amd64 AMI (라이선스 포함 AMI를 잘못 고르는 일을 막는다)
data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

# 인스턴스 유형을 제공하는 가용 영역 중 첫 번째. EBS도 같은 AZ에 만든다.
data "aws_ec2_instance_type_offerings" "az" {
  location_type = "availability-zone"
  filter {
    name   = "instance-type"
    values = [var.instance_type]
  }
}

data "aws_vpc" "default" {
  default = true
}

data "aws_subnet" "default" {
  vpc_id            = data.aws_vpc.default.id
  availability_zone = local.az
  default_for_az    = true
}

data "http" "my_ip" {
  url = "https://checkip.amazonaws.com"
}

locals {
  az = sort(data.aws_ec2_instance_type_offerings.az.locations)[0]
}

resource "aws_key_pair" "this" {
  key_name   = local.prefix
  public_key = file(pathexpand(var.ssh_public_key_path))
}

resource "aws_security_group" "this" {
  name        = local.prefix
  description = "SSH only; Grafana/Prometheus via SSH tunnel"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "SSH"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = local.ssh_cidrs
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_ebs_volume" "data" {
  for_each          = local.volumes
  availability_zone = local.az
  type              = "gp3"
  size              = each.value.size
  iops              = 3000 # gp3 기본 성능. 모든 worker가 같아야 한다(확장성 실험의 고정 조건)
  throughput        = 125
  encrypted         = true
  tags              = { Name = "${local.prefix}-${each.key}", Label = each.key }
}

resource "aws_instance" "this" {
  ami                                  = data.aws_ssm_parameter.ubuntu.value
  instance_type                        = var.instance_type
  subnet_id                            = data.aws_subnet.default.id
  vpc_security_group_ids               = [aws_security_group.this.id]
  key_name                             = aws_key_pair.this.key_name
  associate_public_ip_address          = true
  instance_initiated_shutdown_behavior = "stop"

  root_block_device {
    volume_type = "gp3"
    volume_size = var.root_volume_gib
    encrypted   = true
  }

  metadata_options {
    http_tokens                 = "required" # IMDSv2만
    http_put_response_hop_limit = 2          # 실험 스크립트가 호스트에서 인스턴스 정보를 기록할 때 사용
  }

  user_data = templatefile("${path.module}/user-data.sh.tftpl", {
    volumes = { for k, v in local.volumes : k => {
      id    = replace(aws_ebs_volume.data[k].id, "-", "")
      mount = v.mount
    } }
    sut_cores     = var.cpu_cores.sut
    driver_cores  = var.cpu_cores.driver
    monitor_cores = var.cpu_cores.monitor
  })

  # 인스턴스를 의도치 않게 교체하지 않도록, 바뀌어도 무시할 속성. 교체하려면 terraform apply -replace=aws_instance.this
  # - ami: 새 Ubuntu AMI가 게시될 때
  # - user_data: 템플릿을 고쳤을 때(이미 설정된 호스트에는 다시 돌지 않는다)
  # - associate_public_ip_address: 중지 상태에서는 퍼블릭 IP가 없어 다르게 읽혀 교체를 일으킬 수 있다
  lifecycle {
    ignore_changes = [ami, user_data, associate_public_ip_address]
  }

  tags = { Name = local.prefix }
}

resource "aws_volume_attachment" "data" {
  for_each    = local.volumes
  device_name = each.value.device
  volume_id   = aws_ebs_volume.data[each.key].id
  instance_id = aws_instance.this.id
  # 인스턴스가 켜진 채로 볼륨을 떼면 파일시스템이 깨질 수 있으므로 먼저 중지한다
  stop_instance_before_detaching = true
}

resource "aws_ec2_instance_state" "this" {
  instance_id = aws_instance.this.id
  state       = var.instance_state
  depends_on  = [aws_volume_attachment.data]
}
