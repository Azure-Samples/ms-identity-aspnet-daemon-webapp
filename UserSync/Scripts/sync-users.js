function syncUsersForTenant(tenantId) {
    var spinner = $(".spinner").show();
    var error = $(".text-danger").hide();
    var success = $(".success").hide();
    $.ajax({ url: "/api/sync?tenantId=" + encodeURIComponent(tenantId) })
        .done(function () {
            spinner.hide("slow");
            success.fadeIn().delay(1000).queue(function () { location.reload(); });
        })
        .fail(function (response) {
            if (response.status === 403) {
                window.location.replace("/Account/GrantPermissions");
                return;
            }
            error.show();
            spinner.hide();
        });
}
