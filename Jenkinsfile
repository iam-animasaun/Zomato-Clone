pipeline {
    agent { label 'jenkins-agent' }

    options {
        timestamps()
        timeout(time: 30, unit: 'MINUTES')
        disableConcurrentBuilds()
        buildDiscarder(logRotator(numToKeepStr: '10'))
    }

    environment {
        DOCKERHUB_REPO = 'olatomiwa17/zomato-clone'
        DOCKER_BUILDKIT = '1'
        // Local registry on the homelab network: deploys pull from here (fast, no internet).
        // Docker Hub stays as the public copy.
        LOCAL_REGISTRY = '192.168.20.90:5000'
        LOCAL_IMAGE = '192.168.20.90:5000/zomato'
    }

    stages {
        stage('Git Checkout') {
            steps {
                checkout scm
                script {
                    // Immutable tag: build number + short commit SHA.
                    // Unlike "latest", it always points at one exact build.
                    def sha = sh(returnStdout: true, script: 'git rev-parse --short=7 HEAD').trim()
                    env.IMAGE_TAG = "${env.BUILD_NUMBER}-${sha}"
                }
                echo "Image will be ${env.DOCKERHUB_REPO}:${env.IMAGE_TAG}"
            }
        }

        // stage('SonarQube Analysis') {
        //    steps {
        //        script {
        //            def scannerHome = tool 'sonar-scanner'
        //            withSonarQubeEnv('sonar-server') {
        //                sh "${scannerHome}/bin/sonar-scanner"
        //            }
        //        }
        //    }
        // }

        //stage('Quality Gate') {
        //    steps {
        //        // Waits for SonarQube's webhook callback; fails the build if the gate fails.
        //        timeout(time: 5, unit: 'MINUTES') {
        //            waitForQualityGate abortPipeline: true
        //        }
        //    }
       // }
        stage('Install & Test') {
            steps {
                // Builds only the "test" stage of the Dockerfile: npm ci + unit tests
                // on Node 18, the same toolchain as the production image.
                sh 'docker build --target test -t "$DOCKERHUB_REPO:test-$IMAGE_TAG" .'
            }
            post {
                always {
                    sh 'docker image rm "$DOCKERHUB_REPO:test-$IMAGE_TAG" || true'
                }
            }
        }

        stage('OWASP Dependency-Check') {
            steps {
                // Report-only: the vulnerability database is refreshed by the separate
                // dc-db-update job, so this stage runs with --noupdate to stay fast.
                // CHANGE if needed: tool name from Manage Jenkins > Tools > Dependency-Check.
                dependencyCheck additionalArguments: '--scan package-lock.json --format XML --format HTML --noupdate --data /home/jenkins/dc-data --disableNodeAudit --disableYarnAudit',
                                odcInstallation: 'DP-Check'
                dependencyCheckPublisher pattern: '**/dependency-check-report.xml'
            }
        }
        stage('Trivy FS Scan') {
            steps {
                // Report-only: scans the repo (package-lock.json) for vulnerable libraries
                // and for committed secrets. The long timeout covers a slow database download.
                sh '''
                    trivy fs --scanners vuln,secret --severity HIGH,CRITICAL \
                        --skip-db-update --timeout 15m --format table --output trivy-fs.txt .
                '''
            }
            post {
                always {
                    archiveArtifacts artifacts: 'trivy-fs.txt', allowEmptyArchive: true
                }
            }
        }
        stage('Build Image') {
            steps {
                sh 'docker build --pull --build-arg REFRESH_DATE="$(date +%F)" -t "$DOCKERHUB_REPO:$IMAGE_TAG" .'
            }
        }
        stage('Trivy Image Scan') {
            steps {
                // Runs BEFORE the push, so a failing scan stops a bad image reaching Docker Hub.
                // 1) full report of fixable HIGH/CRITICAL findings (never fails the build)
                // 2) the gate: fails only on fixable CRITICAL findings
                sh '''
                    trivy image --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed \
                        --skip-db-update --timeout 15m --format table --output trivy-image.txt \
                        "$DOCKERHUB_REPO:$IMAGE_TAG"
                    trivy image --scanners vuln --severity CRITICAL --ignore-unfixed \
                        --exit-code 1 --skip-db-update --timeout 15m --quiet \
                        "$DOCKERHUB_REPO:$IMAGE_TAG"
                '''
            }
            post {
                always {
                    archiveArtifacts artifacts: 'trivy-image.txt', allowEmptyArchive: true
                }
            }
        }
        stage('Smoke Test') {
            steps {
                // Start the image we are about to publish and check that it really works.
                // The port is chosen by Docker (127.0.0.1 only), so builds never clash.
                sh '''
                    set -eu
                    NAME="smoke-${BUILD_NUMBER}"
                    docker rm -f "$NAME" > /dev/null 2>&1 || true
                    docker run -d --name "$NAME" -p 127.0.0.1::8080 "$DOCKERHUB_REPO:$IMAGE_TAG"

                    PORT=""
                    for i in $(seq 1 30); do
                        if [ "$(docker inspect -f '{{.State.Running}}' "$NAME")" != "true" ]; then
                            echo "FAIL: the container stopped. Its logs:"
                            docker logs --tail 30 "$NAME"
                            exit 1
                        fi
                        PORT=$(docker port "$NAME" 8080/tcp | head -n1 | sed 's/.*://')
                        if [ -n "$PORT" ] && curl -fsS -o /dev/null "http://127.0.0.1:${PORT}/"; then
                            break
                        fi
                        sleep 1
                    done
                    [ -n "$PORT" ] || { echo "FAIL: no host port was published"; exit 1; }
                    URL="http://127.0.0.1:${PORT}"
                    echo "Testing ${URL}"
                    curl -fsS -o /dev/null "$URL/" || { echo "FAIL: nothing answered on ${URL} within 30 s"; exit 1; }

                    # 1. Wait (up to 30 s) for nginx to answer
                    for i in $(seq 1 30); do
                        curl -fsS -o /dev/null "$URL/" && break
                        sleep 1
                    done

                    # 2. Home page: HTTP 200 and it references a compiled local JavaScript file
                    curl -fsS "$URL/" -o index.smoke.html
                    JS=$(grep -oE 'src="[^"]+[.]js"' index.smoke.html | grep -v 'http' | head -n1 | cut -d'"' -f2)
                    if [ -z "$JS" ]; then
                        echo "FAIL: index.html does not reference any local script. Page received:"
                        head -c 1500 index.smoke.html
                        echo
                        echo "Files in the web root:"
                        docker exec "$NAME" ls -la /usr/share/nginx/html
                        exit 1
                    fi
                    JS=${JS#./}
                    JS="/${JS#/}"
                    
                    # 3. The bundle itself is served
                    CODE=$(curl -s -o /dev/null -w '%{http_code}' "$URL$JS")
                    [ "$CODE" = "200" ] || { echo "FAIL: $JS returned $CODE"; exit 1; }

                    # 4. A missing file is a real 404, not the home page
                    CODE=$(curl -s -o /dev/null -w '%{http_code}' "$URL/does-not-exist.js")
                    [ "$CODE" = "404" ] || { echo "FAIL: missing file returned $CODE"; exit 1; }

                    # 5. Security header is present
                    curl -sI "$URL/" | grep -qi 'x-content-type-options: nosniff' || { echo "FAIL: security header missing"; exit 1; }

                    # 6. The container does not run as root
                    UID_IN=$(docker exec "$NAME" id -u)
                    [ "$UID_IN" != "0" ] || { echo "FAIL: container runs as root"; exit 1; }

                    echo "Smoke test passed (bundle ${JS}, uid ${UID_IN})"
                '''
            }
            post {
                always {
                    sh '''
                        docker logs --tail 30 "smoke-${BUILD_NUMBER}" || true
                        docker rm -f "smoke-${BUILD_NUMBER}" || true
                        rm -f index.smoke.html
                    '''
                }
            }
        }
        stage('Push to Local Registry') {
            steps {
                // The homelab registry has no authentication and is only reachable on the LAN.
                sh '''
                    docker tag "$DOCKERHUB_REPO:$IMAGE_TAG" "$LOCAL_IMAGE:$IMAGE_TAG"
                    docker push "$LOCAL_IMAGE:$IMAGE_TAG"
                '''
            }
        }
        stage('Push to Docker Hub') {
            steps {
                withCredentials([usernamePassword(credentialsId: 'dockerhub',
                                                  usernameVariable: 'DH_USER',
                                                  passwordVariable: 'DH_TOKEN')]) {
                    // Single-quoted so Groovy never interpolates the secret;
                    // the shell reads it from the masked environment variable.
                    sh '''
                        echo "$DH_TOKEN" | docker login -u "$DH_USER" --password-stdin
                        docker push "$DOCKERHUB_REPO:$IMAGE_TAG"
                    '''
                }
            }
        }
    }

    post {
        always {
            sh 'docker logout || true'
            sh 'docker image rm "$DOCKERHUB_REPO:$IMAGE_TAG" "$LOCAL_IMAGE:$IMAGE_TAG" || true'
        }
    }
}
