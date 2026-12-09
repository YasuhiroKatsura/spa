#!/bin/sh

set -eu

CHECK="$1"
shift

ENVS=""
MODULES=""
ALL_ENVS=false
ALL_MODULES=false
TFLINT_CONFIG_CHANGED=false

add_env() {
  case " $ENVS " in
    *" $1 "*) ;;
    *) ENVS="$ENVS $1" ;;
  esac
}

add_module() {
  case " $MODULES " in
    *" $1 "*) ;;
    *) MODULES="$MODULES $1" ;;
  esac
}

has_root_config() {
  for FILE in "terraform/env/$1"/*.tf; do
    [ -f "$FILE" ] && return 0
  done
  return 1
}

has_module_config() {
  for FILE in "terraform/modules/$1"/*.tf; do
    [ -f "$FILE" ] && return 0
  done
  return 1
}

while [ "$#" -gt 0 ]; do
  CHANGED_FILE="$1"
  shift

  case "$CHANGED_FILE" in
    terraform/env/*)
      ENV="${CHANGED_FILE#terraform/env/}"
      ENV="${ENV%%/*}"
      if [ -d "terraform/env/$ENV" ]; then
        add_env "$ENV"
      fi
      ;;
    terraform/modules/*)
      MODULE="${CHANGED_FILE#terraform/modules/}"
      MODULE="${MODULE%%/*}"
      if [ -d "terraform/modules/$MODULE" ] && has_module_config "$MODULE"; then
        add_module "$MODULE"
        ALL_ENVS=true
      fi
      ;;
    terraform/.tflint.hcl)
      TFLINT_CONFIG_CHANGED=true
      ;;
  esac
done

if [ "$ALL_ENVS" = true ]; then
  for ENV_DIR in terraform/env/*; do
    [ -d "$ENV_DIR" ] || continue
    ENV="${ENV_DIR##*/}"
    if has_root_config "$ENV"; then
      add_env "$ENV"
    fi
  done
fi

if [ "$ALL_MODULES" = true ]; then
  for MODULE_DIR in terraform/modules/*; do
    [ -d "$MODULE_DIR" ] || continue
    MODULE="${MODULE_DIR##*/}"
    if has_module_config "$MODULE"; then
      add_module "$MODULE"
    fi
  done
fi

case "$CHECK" in
  tflint)
    if [ -z "$ENVS" ] && [ -z "$MODULES" ] && [ "$TFLINT_CONFIG_CHANGED" != true ]; then
      echo "No Terraform configurations matched the changed files." >&2
      exit 1
    fi
    tflint --chdir=terraform --config=.tflint.hcl --init
    ;;
  validate)
    if [ -z "$ENVS" ]; then
      echo "No Terraform environments matched the changed files." >&2
      exit 1
    fi
    ;;
  *)
    echo "Unsupported check: $CHECK" >&2
    exit 1
    ;;
esac

for ENV in $ENVS; do
  echo "Running $CHECK for terraform/env/$ENV"
  if [ "$CHECK" = "tflint" ]; then
    tflint --chdir="terraform/env/$ENV" --config=../../.tflint.hcl -f compact
  else
    terraform -chdir="terraform/env/$ENV" validate -no-color
  fi
done

if [ "$CHECK" = "tflint" ]; then
  for MODULE in $MODULES; do
    echo "Running tflint for terraform/modules/$MODULE"
    tflint --chdir="terraform/modules/$MODULE" --config=../../.tflint.hcl -f compact
  done
fi
