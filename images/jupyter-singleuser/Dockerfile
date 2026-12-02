FROM quay.io/jpaulraj_se_jboss/jupyter:1.6
USER root
RUN python -m pip install --no-cache-dir jupyterhub==5.2.1 && python -m pip check
RUN mkdir -p /workspace && chgrp 0 /workspace && chmod g=u /workspace
USER 1001
