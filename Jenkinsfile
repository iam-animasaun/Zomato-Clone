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

        stage('SonarQube Analysis') {
            steps {
                script {
                    def scannerHome = tool 'sonar-scanner'
                    withSonarQubeEnv('sonar-server') {
                        sh "${scannerHome}/bin/sonar-scanner"
                    }
                }
            }
        }

        stage('Quality Gate') {
            steps {
                // Waits for SonarQube's webhook callback; fails the build if the gate fails.
                timeout(time: 5, unit: 'MINUTES') {
                    waitForQualityGate abortPipeline: true
                }
            }
        }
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
            sh 'docker image rm "$DOCKERHUB_REPO:$IMAGE_TAG" || true'
        }
    }
}
