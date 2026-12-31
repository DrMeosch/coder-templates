# One Linux machine per person at Azure. Coder keeps the state; the login comes from ARM_* variables of the Coder server.
# What an installation needs for this template: README.md beside this file.
# "Stop" releases the machine (deallocate) and keeps its disk with everything on it.
terraform {
  required_version = ">= 1.14" # actions
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "5.16.0"
    }
    coder = {
      source  = "coder/coder"
      version = "2.20.0"
    }
  }
}

provider "azurerm" {
  features {}
  resource_provider_registrations = "none"
}

variable "resource_group" {
  type        = string
  description = "Resource group of the machines."
}

variable "location" {
  type        = string
  description = "Azure region of the machines."
}

variable "subnet_id" {
  type        = string
  description = "Full id of an existing subnet for the machines. Its firewall rules decide what they can reach."
}

variable "public_ip" {
  type        = bool
  description = "Give each machine its own public address as its way to the internet. Off: the subnet has to provide one."
  default     = false
}

variable "gateway_url" {
  type        = string
  description = "Address of the model gateway, without a slash at the end."

  validation {
    condition     = can(regex("^https?://[^\\s\"'$`\\\\]*[^\\s\"'$`\\\\/]$", var.gateway_url))
    error_message = "gateway_url must be an http(s) address without a slash at the end."
  }
}

variable "bql_url" {
  type        = string
  description = "Address of the MCP server for web search, without a slash at the end; the template adds /mcp."

  validation {
    condition     = can(regex("^https?://[^\\s\"'$`\\\\]*[^\\s\"'$`\\\\/]$", var.bql_url))
    error_message = "bql_url must be an http(s) address without a slash at the end."
  }
}

data "coder_workspace" "me" {}
data "coder_workspace_owner" "me" {}

data "coder_parameter" "size" {
  name         = "size"
  display_name = "Size"
  description  = "Can be changed later: the machine restarts, everything on it stays."
  type         = "string"
  default      = "Standard_E2as_v5"
  mutable      = true

  option {
    name  = "Small (2 processors, 16 GB)"
    value = "Standard_E2as_v5"
  }
  option {
    name  = "Medium (4 processors, 32 GB)"
    value = "Standard_E4as_v5"
  }
  option {
    name  = "Large (8 processors, 32 GB)"
    value = "Standard_D8as_v5"
  }
}

locals {
  # From Coder's fixed number of the machine: a new user name must not lead to a new machine
  name = "coder-${data.coder_workspace.me.id}"
  tags = {
    owner = data.coder_workspace_owner.me.name
    # When Azure itself switches the machine off (policy coder-off-after-23h): 23 hours after this start, UTC
    off-at = formatdate("hhmm", timeadd(plantimestamp(), "-1h"))
  }
}

resource "coder_agent" "main" {
  arch = "amd64"
  os   = "linux"
  # The machine proves who it is with Azure's signature, so no password lies on it
  auth = "azure-instance-identity"
  # Without these, git and others wait for a key press that no agent sends
  env = {
    GIT_PAGER   = "cat"
    PAGER       = "cat"
    GATEWAY_URL = var.gateway_url
    BQL_URL     = var.bql_url
  }
  startup_script = join("\n", [
    "echo ${filebase64("${path.module}/atwork")} | base64 -d | sudo install -m 755 /dev/stdin /usr/local/bin/atwork",
    file("${path.module}/start.sh"),
  ])
}

resource "coder_agent_instance" "machine" {
  agent_id    = coder_agent.main.id
  instance_id = azurerm_linux_virtual_machine.machine.virtual_machine_id
}

# What atwork reports to. Coder moves the switch-off time on while its state is "working".
resource "coder_app" "work" {
  agent_id     = coder_agent.main.id
  slug         = "work"
  display_name = "Agent at work"
  command      = "ps -fu coder"
}

resource "terraform_data" "region" {
  input = var.location

  lifecycle {
    ignore_changes = [input]
  }
}

resource "azurerm_public_ip" "machine" { # a way out to the internet; the firewall rules let nothing in
  count = var.public_ip ? 1 : 0

  name                = "${local.name}-ip"
  location            = terraform_data.region.output
  resource_group_name = var.resource_group
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = { owner = local.tags.owner }

  lifecycle {
    # When public_ip is switched off, the card must let go of the address before Azure allows deleting it
    create_before_destroy = true
    ignore_changes        = [name, location, resource_group_name]
  }
}

resource "azurerm_network_interface" "machine" {
  name                = "${local.name}-nic"
  location            = var.location
  resource_group_name = var.resource_group
  tags                = { owner = local.tags.owner }

  ip_configuration {
    name                          = "internal"
    subnet_id                     = var.subnet_id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = one(azurerm_public_ip.machine[*].id)
  }

  lifecycle {
    # Azure cannot move a card to another virtual network
    ignore_changes = [name, location, resource_group_name, ip_configuration[0].subnet_id]
  }
}

resource "azurerm_linux_virtual_machine" "machine" {
  name                  = local.name
  computer_name         = "linux"
  location              = var.location
  resource_group_name   = var.resource_group
  size                  = data.coder_parameter.size.value
  network_interface_ids = [azurerm_network_interface.machine.id]
  tags                  = local.tags

  # Azure insists on a key. Its private half was thrown away, and first-boot.sh removes it from the machine
  admin_username = "azadmin"
  admin_ssh_key {
    username   = "azadmin"
    public_key = file("${path.module}/unused.pub")
  }

  user_data = base64encode(templatefile("${path.module}/first-boot.sh.tftpl", {
    init_script = base64encode(coder_agent.main.init_script)
  }))

  os_disk {
    name                 = "${local.name}-os"
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
    disk_size_gb         = 128
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  lifecycle {
    # A newer template must never replace a machine: its disk, with all work on it, would be deleted. So everything
    # that could lead to a new machine is fixed at its creation; only size and tags follow the template.
    ignore_changes = [
      name, computer_name, location, resource_group_name, admin_username, admin_ssh_key,
      user_data, os_disk, source_image_reference,
    ]

    # Names are unique per person, so this is also the limit of one machine per person. No template ID: Coder only
    # checks a new template, with the made-up name "default"
    precondition {
      condition     = data.coder_workspace.me.name == "linux" || data.coder_workspace.me.template_id == ""
      error_message = "The machine must have the name \"linux\". Each person can have one."
    }
  }
}

# On the workspace page, also when the agent never connects: then a missing way out of the network is the first suspect
resource "coder_metadata" "machine" {
  resource_id = azurerm_linux_virtual_machine.machine.id

  item {
    key   = "Public IP"
    value = var.public_ip ? "yes" : "none, the network has to provide the internet"
  }
}

resource "terraform_data" "power" {
  input = "${data.coder_workspace.me.transition} ${plantimestamp()}" # new at every build, so the action always runs

  lifecycle {
    action_trigger {
      events  = [after_create, after_update]
      actions = [action.azurerm_virtual_machine_power.machine]
    }
  }
}

# One action without a condition: with a condition Terraform could not delete the machine any more
action "azurerm_virtual_machine_power" "machine" {
  config {
    virtual_machine_id = azurerm_linux_virtual_machine.machine.id
    power_action       = data.coder_workspace.me.transition == "start" ? "power_on" : "deallocate"
  }
}
