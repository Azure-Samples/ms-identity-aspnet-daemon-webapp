using System;
using System.Collections;
using System.Collections.Generic;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Security.Claims;
using System.Threading;
using System.Threading.Tasks;
using System.Web;
using System.Web.Mvc;
using System.Web.Routing;
using Microsoft.Owin;
using Microsoft.Identity.Client;
using UserSync;
using UserSync.Controllers;

internal class Functional
{
    const string Tenant = "11111111-1111-1111-1111-111111111111";

    static void Check(bool ok)
    {
        if (!ok) throw new InvalidOperationException();
    }

    sealed class Context : HttpContextBase
    {
        readonly IDictionary items = new Hashtable();
        public override IDictionary Items { get { return items; } }
    }

    sealed class Graph : SyncController
    {
        public Graph(HttpStatusCode code) : this(new Fixture(code)) { }
        Graph(Fixture fixture) : base(fixture, fixture.GetHttpClient()) { }
    }

    sealed class Fixture : HttpMessageHandler, IMsalHttpClientFactory
    {
        readonly HttpStatusCode code;
        readonly HttpClient client;
        bool tokenRequested;
        public Fixture(HttpStatusCode code)
        {
            this.code = code;
            client = new HttpClient(this);
        }

        public HttpClient GetHttpClient() { return client; }

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellation)
        {
            var uri = request.RequestUri;
            if (uri.Host == "login.microsoftonline.com" && uri.AbsolutePath == "/common/discovery/instance")
                return Json(HttpStatusCode.OK, "{\"tenant_discovery_endpoint\":\"https://login.microsoftonline.com/" + Tenant +
                    "/v2.0/.well-known/openid-configuration\",\"metadata\":[{\"preferred_network\":\"login.microsoftonline.com\"," +
                    "\"preferred_cache\":\"login.microsoftonline.com\",\"aliases\":[\"login.microsoftonline.com\"]}]}");
            if (uri.GetLeftPart(UriPartial.Path) == "https://login.microsoftonline.com/" + Tenant + "/oauth2/v2.0/token")
            {
                var form = HttpUtility.ParseQueryString(await request.Content.ReadAsStringAsync());
                Check(request.Method == HttpMethod.Post && form["grant_type"] == "client_credentials" &&
                    form["scope"] == "https://graph.microsoft.com/.default" && form["client_id"] == Startup.clientId &&
                    form["client_secret"] == "synthetic-only");
                tokenRequested = true;
                return Json(HttpStatusCode.OK, "{\"access_token\":\"offline-token\",\"token_type\":\"Bearer\",\"expires_in\":3600}");
            }
            Check(tokenRequested);
            Check(request.Method == HttpMethod.Get && request.RequestUri.AbsoluteUri == "https://graph.microsoft.com/v1.0/users");
            Check(request.Headers.Authorization.Scheme == "Bearer" && request.Headers.Authorization.Parameter == "offline-token");
            return Json(code, "{\"value\":[{\"id\":\"fixture\"}]}");
        }

        static HttpResponseMessage Json(HttpStatusCode status, string json)
        {
            return new HttpResponseMessage(status) { Content = new StringContent(json, System.Text.Encoding.UTF8, "application/json") };
        }
    }

    static int Main(string[] args)
    {
        try
        {
            Startup.clientId = "22222222-2222-2222-2222-222222222222";
            Startup.clientSecret = "synthetic-only";
            if (args.Single() == "interactive-challenge")
            {
                var context = new Context();
                var owin = new OwinContext();
                context.Items["owin.Environment"] = owin.Environment;
                var account = new AccountController();
                account.ControllerContext = new ControllerContext(context, new RouteData(), account);
                account.SignIn();
                var challenge = owin.Authentication.AuthenticationResponseChallenge;
                Check(challenge.AuthenticationTypes.Single() == "OpenIdConnect" && challenge.Properties.RedirectUri == "/User");
            }
            else if (args[0] == "daemon-sync")
            {
                new Graph(HttpStatusCode.OK).GetAsync(Tenant).GetAwaiter().GetResult();
                Check(SyncController.GetUsersForTenant(Tenant).Single().id == "fixture");
                Check(SyncController.GetUsersForTenant("other").Count == 0);
            }
            else if (args[0] == "consent-required")
            {
                try
                {
                    new Graph(HttpStatusCode.Forbidden).GetAsync(Tenant).GetAwaiter().GetResult();
                    return 1;
                }
                catch (System.Web.Http.HttpResponseException ex)
                {
                    Check(ex.Response.StatusCode == HttpStatusCode.Forbidden && SyncController.GetUsersForTenant(Tenant).Count == 0);
                }
                Thread.CurrentPrincipal = new ClaimsPrincipal(new ClaimsIdentity(new[] {
                    new Claim("http://schemas.microsoft.com/identity/claims/tenantid", Tenant)
                }, "offline"));
                var account = new AccountController();
                Check(account.GrantPermissions(null, null, null, null) is ViewResult);
                var consent = (RedirectResult)account.RequestPermissions();
                var uri = new Uri(consent.Url);
                var query = HttpUtility.ParseQueryString(uri.Query);
                Check(uri.GetLeftPart(UriPartial.Path) == "https://login.microsoftonline.com/" + Tenant + "/adminconsent" &&
                    query["client_id"] == Startup.clientId && query["redirect_uri"] == "https://localhost:44316/Account/GrantPermissions");
            }
            else return 1;
            return 0;
        }
        catch (Exception ex)
        {
            // Only emit a type; never serialize exception messages or response payloads.
            Console.Error.WriteLine(ex.GetType().Name);
            return 1;
        }
    }
}
