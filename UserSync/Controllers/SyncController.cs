/*
 The MIT License (MIT)

Copyright (c) 2015 Microsoft Corporation

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/

using Microsoft.Identity.Client;
using Newtonsoft.Json;
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Threading.Tasks;
using System.Web.Http;
using UserSync.Models;
using UserSync.Utils;

namespace UserSync.Controllers
{
    public class SyncController : ApiController
    {
        private const string AuthorityFormat = "https://login.microsoftonline.com/{0}/v2.0";

        private const string MSGraphScope = "https://graph.microsoft.com/.default";
        private const string MSGraphQuery = "https://graph.microsoft.com/v1.0/users";

        private static ConcurrentDictionary<string, List<MSGraphUser>> usersByTenant = new ConcurrentDictionary<string, List<MSGraphUser>>();

        private static readonly HttpClient GraphClient = new HttpClient();

        private readonly IMsalHttpClientFactory tokenTransport;
        private readonly HttpClient graphTransport;

        public SyncController() : this(null, GraphClient) { }

        protected SyncController(IMsalHttpClientFactory tokenTransport, HttpClient graphTransport)
        {
            this.tokenTransport = tokenTransport;
            this.graphTransport = graphTransport;
        }

        [Authorize]
        public async Task GetAsync(string tenantId)
        {
            var builder = ConfidentialClientApplicationBuilder.Create(Startup.clientId)
                .WithAuthority(string.Format(AuthorityFormat, tenantId))
                .WithRedirectUri(Startup.redirectUri)
                .WithClientSecret(Startup.clientSecret);
            if (tokenTransport != null)
                builder = builder.WithHttpClientFactory(tokenTransport);
            var daemonClient = builder.Build();

            var appCache = new MSALAppTokenMemoryCache(daemonClient.AppTokenCache);
            new MSALUserTokenMemoryCache(daemonClient.UserTokenCache);
            var result = await daemonClient.AcquireTokenForClient(new[] { MSGraphScope })
                .ExecuteAsync();
            using (var request = new HttpRequestMessage(HttpMethod.Get, MSGraphQuery))
            {
                request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
                request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", result.AccessToken);
                using (var response = await graphTransport.SendAsync(request))
                {
                    if (response.StatusCode == System.Net.HttpStatusCode.Forbidden)
                        appCache.Clear(Startup.clientId);
                    if (!response.IsSuccessStatusCode)
                        throw new HttpResponseException(response.StatusCode);

                    // This sample stores only the first page.
                    string json = await response.Content.ReadAsStringAsync();
                    usersByTenant[tenantId] = JsonConvert.DeserializeObject<MsGraphUserListResponse>(json).value;
                }
            }
        }

        public static List<MSGraphUser> GetUsersForTenant(string tenantId)
        {
            List<MSGraphUser> users = null;
            usersByTenant.TryGetValue(tenantId, out users);
            return users ?? new List<MSGraphUser>();
        }
    }
}