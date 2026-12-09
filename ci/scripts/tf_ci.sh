#!/bin/sh

set -eu

usage() {
  echo "Usage: $0 {lint|fmt|plan|apply|manage} [AWS_ENV] [delete|start]" >&2
  exit 2
}

has_root_config() {
  for FILE in "$1"/*.tf; do
    [ -f "$FILE" ] && return 0
  done
  return 1
}

run_lint() {
  echo -e "\e[34mChanging directory to terraform root.\e[0m"
  cd terraform/
  echo "current directory: $(pwd)"

  echo -e "\e[34mInitializing TFLint.\e[0m"
  tflint --init

  for CONFIG_DIR in env/* modules/*; do
    [ -d "$CONFIG_DIR" ] || continue
    if ! has_root_config "$CONFIG_DIR"; then
      continue
    fi

    echo -e "\e[34mRunning TFLint for terraform/$CONFIG_DIR\e[0m"
    tflint --chdir="$CONFIG_DIR" -f compact --config=../../.tflint.hcl
  done

  echo "Task completed successfully!"
}

run_fmt() {
  echo -e "\e[34mRunning terraform fmt.\e[0m"
  terraform fmt -check -diff -recursive terraform/
  echo "Task completed successfully!"
}

run_environment_action() {
  ACTION="$1"
  AWS_ENV="$2"

  case "$AWS_ENV" in
    ""|*[!a-zA-Z0-9_-]*)
      echo "Invalid AWS environment: $AWS_ENV" >&2
      exit 2
      ;;
  esac

  if [ ! -d "terraform/env/$AWS_ENV" ]; then
    echo "Terraform environment not found: $AWS_ENV" >&2
    exit 1
  fi

  echo -e "\e[34mChanging directory to terraform/env/$AWS_ENV\e[0m"
  cd "terraform/env/$AWS_ENV"
  echo "current directory: $(pwd)"

  echo -e "\e[34mInitializing Terraform.\e[0m"
  terraform init

  if [ "$ACTION" = "plan" ]; then
    echo -e "\e[34mRunning Terraform plan.\e[0m"
    terraform plan
  else
    echo -e "\e[34mRunning Terraform apply.\e[0m"
    terraform apply -auto-approve
  fi

  echo "Task completed successfully!"
}

run_resource_manage() {
  AWS_ENV="$1"
  ACTION="$2"

  if [ "$AWS_ENV" != "dev" ]; then
    echo "Resource management is only supported for dev" >&2
    exit 2
  fi

  case "$ACTION" in
    delete)
      RESOURCE_FLAGS='{"api_tasks_enabled":false,"api_stack_enabled":false,"frontend_edge_enabled":false,"s3_enabled":true,"rds_enabled":false}'
      ;;
    start)
      RESOURCE_FLAGS='{"api_tasks_enabled":true,"api_stack_enabled":true,"frontend_edge_enabled":true,"s3_enabled":true,"rds_enabled":false}'
      ;;
    *)
      echo "Invalid resource management action: $ACTION" >&2
      exit 2
      ;;
  esac

  cd "terraform/env/$AWS_ENV"
  terraform init
  terraform plan -var="resource_flags=$RESOURCE_FLAGS"
  terraform apply -auto-approve -var="resource_flags=$RESOURCE_FLAGS"
}

COMMAND="${1:-}"
if [ "$#" -gt 0 ]; then
  shift
fi

case "$COMMAND" in
  lint)
    [ "$#" -eq 0 ] || usage
    run_lint
    ;;
  fmt)
    [ "$#" -eq 0 ] || usage
    run_fmt
    ;;
  plan|apply)
    [ "$#" -eq 1 ] || usage
    run_environment_action "$COMMAND" "$1"
    ;;
  manage)
    [ "$#" -eq 2 ] || usage
    run_resource_manage "$1" "$2"
    ;;
  *)
    usage
    ;;
esac
