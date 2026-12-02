FROM python:3.12-slim
RUN pip install --no-cache-dir jupyterhub==5.2.1 jupyterhub-kubespawner==7.0.0 oauthenticator==17.2.0 && pip check
RUN mkdir -p /data && chgrp 0 /data && chmod g=u /data
USER 1001
