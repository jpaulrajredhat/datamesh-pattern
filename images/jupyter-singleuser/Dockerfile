FROM quay.io/jpaulraj_se_jboss/jupyter:1.6
USER root
RUN python -m pip install --no-cache-dir \
        "jupyterhub==5.2.1" \
        "numpy==1.26.4" \
        "numba==0.59.1" \
    && python -m pip check
RUN mkdir -p /workspace && chgrp 0 /workspace && chmod g=u /workspace
# Package only the known demonstration notebooks; never copy a live PVC.
RUN mkdir -p /opt/datamesh/notebooks \
    && for name in credit_card_fraud_detection.ipynb llm.ipynb model_training.ipynb model_training-trinobk.ipynb model_training-trino.ipynb prediction-advanced.ipynb prediction.ipynb query_loans.ipynb; do \
         test -f "/home/jovyan/work/$name" && cp "/home/jovyan/work/$name" /opt/datamesh/notebooks/ || exit 1; \
       done \
    && chmod 755 /opt/datamesh/notebooks \
    && chmod 644 /opt/datamesh/notebooks/*.ipynb
COPY seed-workspace.py /opt/datamesh/seed-workspace.py
RUN chmod 644 /opt/datamesh/seed-workspace.py
COPY datamesh.py /opt/conda/lib/python3.11/site-packages/datamesh.py
RUN chmod 644 /opt/conda/lib/python3.11/site-packages/datamesh.py
USER 1001
