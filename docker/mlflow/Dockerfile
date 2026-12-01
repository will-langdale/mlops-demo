FROM docker.io/library/python:3.12-slim-trixie@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016

# MLflow proxies model artefacts to S3 and keeps registry metadata on its SQLite volume
RUN pip install --no-cache-dir mlflow==3.17.2 boto3==1.44.16 \
    && install -d -o 65532 -g 65532 /var/lib/mlflow
ENV HOME=/tmp PYTHONDONTWRITEBYTECODE=1
USER 65532:65532
ENTRYPOINT ["mlflow", "server"]
