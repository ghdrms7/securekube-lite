# 공식 nginx-unprivileged 이미지를 베이스로, OS 패키지만 최신 보안 패치로 올린 이미지.
# 베이스는 digest 로 고정한다. (공식 이미지가 아직 패치를 반영하지 않았을 때 쓰는 방법)
# 주의: apk upgrade 는 빌드 시점의 저장소 상태를 따르므로 같은 Dockerfile 이라도 날짜가 다르면 결과가 다르다.
#       그래서 재현성은 "빌드 결과 이미지의 digest 를 서명"하는 것으로 확보한다.
FROM nginxinc/nginx-unprivileged:1.31.7-alpine@sha256:b5047b9b76845eac124358373c6852377c52e4b05834a47647e955dd91cb8f1e

USER root
RUN apk upgrade --no-cache
# 베이스 이미지와 같은 비root 사용자로 되돌린다
USER 101
