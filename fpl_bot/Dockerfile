# Звичайний офіційний Alpine Linux (сам підбирає образ під процесор: Pi, ПК тощо)
FROM alpine:3.21

# Python з requests — для бота, git і ssh — щоб забрати код і пушити ідеї
RUN apk add --no-cache python3 py3-requests git openssh-client openssh-keygen

COPY run.sh /
RUN chmod a+x /run.sh

CMD [ "/run.sh" ]
