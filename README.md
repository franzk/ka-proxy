# ka-proxy

A simple yet powerful Nginx-based reverse proxy container that dynamically routes traffic to different services based on domain names. This proxy automatically handles HTTP to HTTPS redirection and SSL termination for your web applications.

## Description

ka-proxy is a Docker-based reverse proxy solution that:

- Routes traffic to different services based on domain names
- Handles SSL termination
- Obtains and renews Let's Encrypt certificates automatically (or uses your own certificates)
- Automatically redirects HTTP traffic to HTTPS
- Configures itself dynamically based on a JSON configuration file
- Is designed to be easily deployed and updated via GitHub Actions

![ka-proxy app flow](./ka-proxy-af.svg)

## Features

- **Dynamic Configuration**: Define your services and domains in a simple JSON format
- **Automatic HTTPS**: Let's Encrypt certificates obtained and renewed automatically, with an optional alert on failure
- **Resilient**: Nginx starts even when a certificate is not there yet or a service is down
- **Upload size per app**: configurable `client_max_body_size`
- **Docker-based**: Runs in a containerized environment for easy deployment
- **GitHub Actions Integration**: Automated deployment workflow
- **Zero-downtime Updates**: Updates proxy configuration without affecting other services

## Installation

### Prerequisites

- Docker and Docker Compose installed on your server
- A server with ports 80 and 443 available
- For Let's Encrypt: DNS records of your domains pointing to the server
- For manual certificates only: certificates placed in the directory specified by `CERTS_PATH`

### Setup Steps

1. **Clone the repository**:

   ```bash
   git clone https://github.com/franzk/ka-proxy.git
   cd ka-proxy
   ```

2. **Configure your applications**:
   Create an `apps.json` file based on the provided example:

   ```bash
   cp apps.json.example apps.json
   ```

   Then edit the `apps.json` file to include your domains and services.

3. **Set the certificates paths**:
   Edit the `.env` file:

   ```bash
   # manual certificates (apps with "certsPath")
   CERTS_PATH=/path/to/your/ssl/certificates
   # where Let's Encrypt certificates and account are kept on the host
   LETSENCRYPT_PATH=/etc/ssl/ka-proxy-letsencrypt
   ```

4. **Run the proxy**:

   ```bash
   docker-compose up -d
   ```

## Configuration

### Apps.json Structure

The `apps.json` file is the core configuration file that defines how traffic is routed. Each entry contains:

| Field         | Required | Description                                                                                              |
| ------------- | -------- | -------------------------------------------------------------------------------------------------------- |
| `domains`     | yes      | Domains served by the app. The first one names the Let's Encrypt certificate.                            |
| `service`     | yes      | Docker service name on the `ka-proxy-network` network                                                    |
| `port`        | yes      | Port of the service                                                                                      |
| `certsPath`   | no       | Directory holding your own `fullchain.pem` and `privkey.pem`. **Leave it out to use Let's Encrypt.**     |
| `maxBodySize` | no       | Max request body (uploads), Nginx syntax (`50m`, `1g`). Default: `10m`.                                  |

```json
[
	{
		"domains": ["my-project.net", "www.my-project.net"],
		"service": "landing-page-site",
		"port": 80,
		"maxBodySize": "50m"
	},
	{
		"domains": ["api.my-project.net"],
		"service": "my-api",
		"port": 8080
	},
	{
		"domains": ["app.legacy.com"],
		"service": "legacy-app",
		"port": 80,
		"certsPath": "/etc/ssl/ka-proxy/legacy"
	}
]
```

Requests for a domain that is not in `apps.json` are refused.

### Let's Encrypt certificates (default)

For each app without `certsPath`, ka-proxy obtains one certificate covering all its `domains` with the HTTP-01 challenge (served on port 80, nothing to create beforehand), then checks it every 12 hours and renews it 30 days before it expires. After each new certificate, Nginx configuration is regenerated and reloaded without downtime.

- While a certificate does not exist yet (first start, DNS not ready), the domain is served with a self-signed placeholder and a new attempt is made every hour.
- Certificates are stored on the host in `LETSENCRYPT_PATH` (default `/etc/ssl/ka-proxy-letsencrypt`), so they survive rebuilds.
- Logs: `docker logs ka-proxy 2>&1 | grep acme`. Every failure is logged as `[ka-proxy][acme] ... ERROR: ...`.

Optional environment variables (in `.env`, or as GitHub secrets, see below):

- `ACME_EMAIL`: email given to Let's Encrypt (expiry notices). Without it, no email is registered.
- `ALERT_WEBHOOK_URL`: URL receiving a POST with a plain text message when a certificate cannot be obtained or renewed, or expires in less than 14 days. Works out of the box with [ntfy](https://ntfy.sh) (`https://ntfy.sh/<your-secret-topic>`, then subscribe to the topic in the ntfy app).
- `ACME_STAGING=1`: use the Let's Encrypt staging server (for tests, certificates are not trusted by browsers).

### Manual certificates

Apps with `certsPath` use your own certificates, organized as follows:

```
CERTS_PATH/
├── domain1/
│   ├── fullchain.pem
│   ├── privkey.pem
└── ...
```

`certsPath` must be an absolute path located within `CERTS_PATH` as seen in the container (`/etc/ssl/ka-proxy`), for example `/etc/ssl/ka-proxy/domain1`. If the files are missing, a self-signed placeholder is used and a warning is logged, instead of Nginx failing to start.

## GitHub Actions Deployment

This project includes a GitHub Actions workflow for automated deployment

### How the Deployment Works

1. When code is pushed to the `main` branch, the workflow is triggered
2. The workflow connects to your server via SSH
3. It copies the necessary configuration files to the server
4. It rebuilds and restarts only the proxy service without affecting other services

### Required Secrets

To use the GitHub Actions workflow, you need to set up the following secrets in your GitHub repository:

- `SSH_PRIVATE_KEY`: Your SSH private key for connecting to the server
- `SSH_USER`: Username for SSH connection
- `SSH_HOST`: Hostname or IP address of your server
- `APPS_JSON`: (Optional) Contains the content of your apps.json file - this allows you to keep sensitive domain configuration information secure by storing it as a GitHub secret rather than committing it to the repository
- `ACME_EMAIL`: (Optional) Email given to Let's Encrypt
- `ALERT_WEBHOOK_URL`: (Optional) URL called when a certificate cannot be obtained or renewed

## Technical Details

The diagram below illustrates how `ka-proxy` works:

![ka-proxy architecture](./ka-proxy-flowchart.svg)

### Architecture

ka-proxy uses a simple but effective architecture:

1. The Nginx container acts as the frontend, receiving all HTTP/HTTPS requests
2. Based on the hostname in the request, it routes traffic to the appropriate service
3. Communications between services happen on an internal Docker network

### Dynamic Configuration Generation

The `generate_nginx_config.sh` script:

1. Reads the `apps.json` file during container startup
2. Dynamically generates the Nginx configuration with server blocks for each domain
3. Configures HTTP to HTTPS redirection
4. Sets up SSL termination with the Let's Encrypt or manual certificates (or a placeholder while they are missing)
5. Configures proxy settings to pass the original host and client IP to the backend services

### Docker Networking

The proxy creates a Docker network named `ka-proxy-network`. Make sure your services are connected to this network to be accessible by the proxy.

## Troubleshooting

- **Certificate Issues**: Look for `[ka-proxy]` warnings and `[ka-proxy][acme]` errors in `docker logs ka-proxy`. For Let's Encrypt, check that the DNS records point to the server and that port 80 is reachable from the Internet
- **413 Request Entity Too Large**: raise `maxBodySize` for the app
- **Connection Refused**: Make sure your services are running and accessible within the Docker network named `ka-proxy-network`
- **Name Resolution**: The proxy uses Docker's internal DNS. Make sure service names match exactly

## Contributing

Contributions are welcome! Please feel free to submit a Pull Request.
