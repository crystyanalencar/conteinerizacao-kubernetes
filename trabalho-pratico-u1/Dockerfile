FROM python:3.12-slim
# Logs do Python aparecem na hora no docker logs (sem buffer de stdout).
ENV PYTHONUNBUFFERED=1
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
# Só o que o backend usa, em lista explícita: a imagem não depende do que mais houver na pasta.
COPY run.py ./
COPY guess/ ./guess/
COPY repository/ ./repository/
# Roda sem root dentro do contêiner.
RUN useradd --system --uid 10001 --no-create-home app
USER app
ENV FLASK_APP=run.py
EXPOSE 5000
CMD ["flask", "run", "--host=0.0.0.0", "--port=5000"]
