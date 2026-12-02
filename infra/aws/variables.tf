variable "owner" {
  description = "이 환경을 만든 사람(영문·숫자·하이픈). 리소스 이름과 태그에 들어간다. 예: jungjs"
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9-]{2,20}$", var.owner))
    error_message = "owner는 소문자·숫자·하이픈 2~20자."
  }
}

variable "name" {
  description = "리소스 이름 접두사"
  type        = string
  default     = "bigdata-tpcx-iot"
}

variable "region" {
  type    = string
  default = "ap-northeast-2"
}

variable "instance_type" {
  description = "실험 스크립트의 CPU 배분(코어 16개 기준)과 함께 바꿔야 한다"
  type        = string
  default     = "m7i.8xlarge"
}

variable "instance_state" {
  description = "running 또는 stopped. 직접 바꾸지 말고 power.sh를 쓴다(power.auto.tfvars에 기록됨)"
  type        = string
  default     = "running"
  validation {
    condition     = contains(["running", "stopped"], var.instance_state)
    error_message = "instance_state는 running 또는 stopped."
  }
}

variable "ssh_public_key_path" {
  description = "EC2에 등록할 SSH 공개 키. 개인 키는 같은 경로에서 .pub를 뺀 파일"
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}

variable "allowed_ssh_cidrs" {
  description = "SSH를 허용할 CIDR 목록. 비우면 terraform을 실행한 PC의 공인 IP(/32)만 허용"
  type        = list(string)
  default     = []
}

variable "root_volume_gib" {
  type    = number
  default = 100
}

variable "master_volume_gib" {
  type    = number
  default = 50
}

variable "worker_volume_gib" {
  description = "worker EBS 6개 각각의 크기. SF 9,600만까지 200, 1억9,200만은 400, 3억8,400만은 800 이상"
  type        = number
  default     = 200
}

variable "observability_volume_gib" {
  type    = number
  default = 100
}

variable "cpu_cores" {
  description = "물리 코어 배분(SMT 형제 단위). 합이 인스턴스 코어 수 이하여야 한다. m7i.8xlarge는 16코어"
  type = object({
    sut     = number
    driver  = number
    monitor = number
  })
  default = { sut = 11, driver = 4, monitor = 1 }
}
