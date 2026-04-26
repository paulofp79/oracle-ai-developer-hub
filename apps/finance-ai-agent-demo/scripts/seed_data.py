#!/usr/bin/env python3
"""Run database setup and seed data."""

import os
import shutil
import subprocess
import sys

# Add backend to path
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "backend"))

from config import EMBEDDING_MODEL_NAME  # noqa: E402
from database.connection import connect_to_oracle  # noqa: E402
from database.seed import run_full_seed  # noqa: E402
from database.setup import create_user_if_needed, run_full_setup  # noqa: E402

ORACLE_CONTAINER_NAME = "oracle-ai-demo"


def get_container_cli():
    """Return the configured container CLI, defaulting to Apple's container command."""
    configured = os.environ.get("AFSA_CONTAINER_CLI")
    if configured:
        return configured
    if shutil.which("container"):
        return "container"
    return "docker"


def run_container_cli(container_cli, args, **kwargs):
    return subprocess.run([container_cli, *args], **kwargs)


def check_container_ready():
    """Check that the container runtime and Oracle container are available."""
    container_cli = get_container_cli()
    if shutil.which(container_cli) is None:
        print(f"ERROR: '{container_cli}' is not installed (or not on your PATH).")
        if container_cli == "container":
            print("  Install Apple's container CLI and run: container system start")
        else:
            print("  Install Docker Desktop from https://www.docker.com/products/docker-desktop")
        sys.exit(1)

    # Check if the container runtime is responsive.
    try:
        if container_cli == "container":
            run_container_cli(
                container_cli,
                ["system", "status"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=10,
            )
        else:
            run_container_cli(
                container_cli,
                ["info"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=10,
            )
    except (subprocess.SubprocessError, OSError):
        print(f"ERROR: '{container_cli}' runtime is not running.")
        if container_cli == "container":
            print("  Run: container system start")
        else:
            print(
                "  Please start Docker Desktop and wait for it to be ready, "
                "then re-run this script."
            )
        sys.exit(1)

    # Check if the Oracle container exists and is running
    result = run_container_cli(
        container_cli,
        ["inspect", ORACLE_CONTAINER_NAME],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        print(f"ERROR: Container '{ORACLE_CONTAINER_NAME}' not found.")
        print("  Start it with:  bash scripts/setup_db.sh")
        sys.exit(1)

    result = run_container_cli(
        container_cli,
        ["exec", ORACLE_CONTAINER_NAME, "true"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        text=True,
    )
    if result.returncode != 0:
        print(f"ERROR: Container '{ORACLE_CONTAINER_NAME}' exists but is not running.")
        print("  Start it with:  bash scripts/setup_db.sh")
        sys.exit(1)

    print(f"  {container_cli} is running and container '{ORACLE_CONTAINER_NAME}' is up.\n")


def main():
    print("=== AFSA - Database Setup & Seed ===\n")

    # Pre-flight: make sure container runtime + Oracle container are available
    print("Checking container environment...")
    check_container_ready()

    # Load embedding model
    print("Loading embedding model...")
    from langchain_huggingface import HuggingFaceEmbeddings

    embedding_model = HuggingFaceEmbeddings(model_name=EMBEDDING_MODEL_NAME)
    print(f"  Model loaded: {EMBEDDING_MODEL_NAME}\n")

    # Create the VECTOR user first (connects as SYSDBA)
    print("Creating database user if needed...")
    create_user_if_needed()

    # Now connect as the VECTOR user
    print("\nConnecting to Oracle Database...")
    conn = connect_to_oracle()

    # Run setup (tables, indexes, graph)
    print("\n--- Running database schema setup ---")
    stores = run_full_setup(conn, embedding_model, skip_user_creation=True)

    # Run seed
    print("\n--- Seeding demo data ---")
    knowledge_base_vs = stores["KNOWLEDGE_BASE"]
    run_full_seed(conn, knowledge_base_vs)

    conn.close()
    print("\n=== All done! ===")


if __name__ == "__main__":
    main()
