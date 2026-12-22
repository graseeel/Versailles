FROM node:26-alpine
WORKDIR /app
COPY server.mjs ./
ENV MAX_PER_PERSON=5 MAX_PER_DAY=50
USER node
EXPOSE 3000
CMD ["node", "server.mjs"]
