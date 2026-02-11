# solarwinds_notifications

Ansible role to mute (suppress) or unmute (resume) alert notifications for a host monitored in SolarWinds Orion via the SWIS REST API.

## Requirements

- SolarWinds Orion with the SWIS REST API enabled (port 17778 by default).
- An Orion account with permission to manage alert suppression.
- The `ansible.builtin.uri` module (included in Ansible core).

## Role Variables

| Variable | Default | Description |
|---|---|---|
| `solarwinds_action` | `mute` | `mute` to suppress alerts, `unmute` to resume them. |
| `solarwinds_host` | `""` | Hostname or IP of the SolarWinds Orion server. |
| `solarwinds_port` | `17778` | SWIS API port. |
| `solarwinds_username` | `""` | Orion API username. |
| `solarwinds_password` | `""` | Orion API password. |
| `solarwinds_node_name` | `{{ inventory_hostname }}` | Caption or IP used to look up the node in Orion. |
| `solarwinds_validate_certs` | `false` | Validate the Orion server TLS certificate. |
| `solarwinds_mute_duration_minutes` | `0` | Minutes to suppress alerts. `0` = indefinite. |

## Usage Examples

### Mute alerts during a maintenance window

```yaml
- hosts: webservers
  roles:
    - role: solarwinds_notifications
      solarwinds_action: mute
      solarwinds_host: orion.example.com
      solarwinds_username: "{{ vault_sw_user }}"
      solarwinds_password: "{{ vault_sw_pass }}"
      solarwinds_mute_duration_minutes: 60
```

### Unmute alerts after maintenance

```yaml
- hosts: webservers
  roles:
    - role: solarwinds_notifications
      solarwinds_action: unmute
      solarwinds_host: orion.example.com
      solarwinds_username: "{{ vault_sw_user }}"
      solarwinds_password: "{{ vault_sw_pass }}"
```

### Mute/unmute inline with other tasks

```yaml
- hosts: dbservers
  tasks:
    - name: Suppress SolarWinds alerts before patching
      ansible.builtin.include_role:
        name: solarwinds_notifications
      vars:
        solarwinds_action: mute
        solarwinds_host: orion.example.com
        solarwinds_username: "{{ vault_sw_user }}"
        solarwinds_password: "{{ vault_sw_pass }}"

    - name: Apply patches
      ansible.builtin.yum:
        name: "*"
        state: latest

    - name: Resume SolarWinds alerts
      ansible.builtin.include_role:
        name: solarwinds_notifications
      vars:
        solarwinds_action: unmute
        solarwinds_host: orion.example.com
        solarwinds_username: "{{ vault_sw_user }}"
        solarwinds_password: "{{ vault_sw_pass }}"
```

## How It Works

1. Queries the SWIS API (`Orion.Nodes`) to find the node URI by caption or IP address.
2. For **mute**: calls `Orion.AlertSuppression.SuppressAlerts` with the node URI and an optional end time.
3. For **unmute**: calls `Orion.AlertSuppression.ResumeAlerts` with the node URI.

All API calls are delegated to `localhost` so no agents or modules are needed on the target hosts.

## License

MIT
