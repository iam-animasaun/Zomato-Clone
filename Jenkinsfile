pipeline {
    agent { label 'jenkins-agent' }

    options {
        timestamps()
        timeout(time: 30, unit: 'MINUTES')
        disableConcurrentBuilds()
        buildDiscarder(logRotator(numToKeepStr: '10'))
    }

    environment {
        // CHANGE: your Docker Hub username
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

        stage('Build Image') {
            steps {
                sh 'docker build -t "$DOCKERHUB_REPO:$IMAGE_TAG" .'
            }
        }

        // Later steps will insert SonarQube, OWASP and Trivy stages
        // BEFORE the push, so a failing scan stops a bad image reaching the registry.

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
