output "control_ip" {
  value = google_compute_address.control.address
}
output "gke_cluster" {
  value = google_container_cluster.site_a.name
}
output "eks_cluster" {
  value = aws_eks_cluster.site_b.name
}
output "next_steps" {
  value = <<-EOT
    gcloud container clusters get-credentials site-a --zone ${var.gke_zone}
    aws eks update-kubeconfig --name site-b --region ${var.aws_region} --alias <CTX_B>
    then run scripts/01-addresses.sh and onwards as before
  EOT
}
