import json
import os

def lambda_handler(event, context):
    print("Event: ", event)
    print("Context: ", context)
    print("env: GITLAB_PROJECT_ID", os.environ.get("GITLAB_PROJECT_ID"))
    print("env: GITLAB_TRIGGER_TOKEN", os.environ.get("GITLAB_TRIGGER_TOKEN"))
    return 'Hello from Lambda!'
